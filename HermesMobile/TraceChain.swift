import Foundation

/// Одна трасса на одно действие пользователя.
///
/// Зачем это нужно. До 4.5.8 каждая сторона называла действие по-своему:
/// приложение — id запуска, сервер — никак, агент — id сессии. События были,
/// связи между ними не было, поэтому вопрос «где именно ушли 6 секунд до
/// первого ответа» не имел ответа: 761 мс подтверждения и 6,25 с вызова модели
/// существовали как два несвязанных числа.
///
/// Здесь появляется одно имя на действие. Оно уезжает заголовком
/// `X-Hermes-Trace`; сервер и агент пишут его в свои строки. Дальше выборка по
/// `traceId` даёт раскол цепочки в порядке времени.
///
/// Метки и бюджеты (мс): `tap` 0, `client_send` 50, `server_accept` 300,
/// `first_token` 2000. Приложение владеет первой, второй и последней; третью
/// присылает сервер — пока только в лог, поэтому она учитывается как
/// «подтверждение ответом», а не как «сервер начал работу».
///
/// Всё, что вышло за бюджет, помечается полем `overbudget`: это и есть
/// автоматический поиск слабого звена, вместо чтения логов глазами.
final class TraceChain {
    static let shared = TraceChain()

    /// Бюджеты звеньев в миллисекундах. Ключ — имя метки.
    /// `tap` сюда не входит: это начало отсчёта, а не звено. Бюджет нуля
    /// превращал любую ненулевую задержку между стартом и первой меткой в
    /// ложное превышение — проверка на стенде это и поймала.
    static let budgets: [String: Double] = [
        "client_send": 50,
        "server_accept": 300,
        "first_token": 2000,
    ]

    private let lock = NSLock()
    private var traceId: String?
    private var action: String?
    private var startedAtMono: Double?
    private var marks: [(name: String, atMono: Double)] = []

    private init() {}

    /// Имя текущего действия. Читается сетевым слоем в момент сборки запроса.
    var currentTraceId: String? {
        lock.lock(); defer { lock.unlock() }
        return traceId
    }

    /// Начинает трассу. Предыдущая, если осталась незакрытой, сбрасывается
    /// молча: незакрытая трасса — это отменённое действие, а не данные.
    func begin(_ action: String) {
        lock.lock(); defer { lock.unlock() }
        traceId = UUID().uuidString
        self.action = action
        startedAtMono = TraceChain.mono()
        marks = []
    }

    /// Ставит метку. Повторная метка с тем же именем игнорируется: важно первое
    /// наступление звена, а не последнее.
    func mark(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        guard startedAtMono != nil else { return }
        guard !marks.contains(where: { $0.name == name }) else { return }
        marks.append((name, TraceChain.mono()))
    }

    /// Закрывает трассу и пишет её одной строкой: метки, длительности звеньев и
    /// те, что вышли за бюджет. Пустая трасса (ни одной метки после старта) не
    /// пишется — это шум.
    func finish(outcome: String = "success", extra: [String: Any] = [:]) {
        lock.lock()
        guard let id = traceId, let action, let startedAt = startedAtMono else {
            lock.unlock(); return
        }
        let capturedMarks = marks
        let marksCopy = capturedMarks
        traceId = nil
        self.action = nil
        startedAtMono = nil
        marks = []
        lock.unlock()

        guard marksCopy.count > 1 else { return }

        var durations: [String: Double] = [:]
        var overbudget: [String] = []
        var previous = startedAt

        for (index, mark) in marksCopy.enumerated() {
            guard index > 0 else {
                // Первая метка — начало отсчёта.
                durations[mark.name] = 0
                continue
            }
            let delta = mark.atMono - previous
            durations[mark.name] = (delta * 1000).rounded()
            if let budget = TraceChain.budgets[mark.name], delta * 1000 > budget {
                overbudget.append(mark.name)
            }
            previous = mark.atMono
        }

        var fields: [String: Any] = [
            "traceId": id,
            "action": action,
            "outcome": outcome,
            "marks": marksCopy.map(\.name),
            "durations": durations,
        ]
        if !overbudget.isEmpty { fields["overbudget"] = overbudget }
        for (key, value) in extra { fields[key] = value }

        HermexLogger.shared.log(
            type: "event",
            screen: "Chain",
            message: overbudget.isEmpty ? "chain" : "chain.overbudget",
            extras: fields
        )
    }

    private static func mono() -> Double {
        ProcessInfo.processInfo.systemUptime
    }
}
