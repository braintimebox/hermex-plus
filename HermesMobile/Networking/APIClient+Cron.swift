import Foundation

extension APIClient {
    func crons() async throws -> CronJobsResponse {
        // HERMEX-FORK 4.4.10: сервер отдаёт голый МАССИВ задач на /api/cron/jobs,
        // а не объект {"jobs": [...]}. Плюс на серверах без cron-API ответ 404 —
        // это «задач нет», а не сбой экрана Tasks.
        let data: Data
        do {
            data = try await sendData(endpoint: .crons, method: "GET")
        } catch APIError.http(let statusCode, _) where statusCode == 404 || statusCode == 405 || statusCode == 501 {
            return CronJobsResponse(jobs: [])
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let wrapped = try? decoder.decode(CronJobsResponse.self, from: data) {
            return wrapped
        }
        if let list = try? decoder.decode([CronJob].self, from: data) {
            return CronJobsResponse(jobs: list)
        }
        return CronJobsResponse(jobs: [])
    }

    func createCron(
        prompt: String,
        schedule: String,
        name: String?,
        deliver: String?,
        skills: [String],
        model: String?,
        provider: String?,
        profile: String?,
        toastNotifications: Bool
    ) async throws -> CronMutationResponse {
        try await send(
            endpoint: .cronCreate,
            method: "POST",
            body: CronCreateRequest(
                prompt: prompt,
                schedule: schedule,
                name: name,
                deliver: deliver,
                skills: skills,
                model: model,
                provider: provider,
                profile: profile,
                toastNotifications: toastNotifications
            )
        )
    }

    func updateCron(
        jobID: String,
        prompt: String?,
        schedule: String?,
        name: String?,
        deliver: String?,
        skills: [String]?,
        model: String?,
        provider: String?,
        profile: String?,
        toastNotifications: Bool?
    ) async throws -> CronMutationResponse {
        try await send(
            endpoint: .cronUpdate,
            method: "POST",
            body: CronUpdateRequest(
                jobId: jobID,
                prompt: prompt,
                schedule: schedule,
                name: name,
                deliver: deliver,
                skills: skills,
                model: model,
                provider: provider,
                profile: profile,
                toastNotifications: toastNotifications
            )
        )
    }

    func cronDeliveryOptions() async throws -> CronDeliveryOptionsResponse {
        try await send(endpoint: .cronDeliveryOptions, method: "GET")
    }

    /// Each job's most recent completion. Unordered on the wire; see
    /// `CronRecentCompletionsResponse.completions`.
    func cronRecent() async throws -> CronRecentCompletionsResponse {
        // 4.4.10: на сервере 0.23.x пути /api/crons/recent нет (есть только
        // /api/cron/jobs) — «нет данных» вместо ошибки на экране Tasks.
        try await sendOrEmpty(endpoint: .cronRecent, method: "GET")
    }

    func deleteCron(jobID: String) async throws -> CronMutationResponse {
        try await send(
            endpoint: .cronDelete,
            method: "POST",
            body: CronJobIDRequest(jobId: jobID, reason: nil)
        )
    }

    func runCron(jobID: String) async throws -> CronMutationResponse {
        try await send(
            endpoint: .cronRun,
            method: "POST",
            body: CronJobIDRequest(jobId: jobID, reason: nil)
        )
    }

    func pauseCron(jobID: String, reason: String? = nil) async throws -> CronMutationResponse {
        try await send(
            endpoint: .cronPause,
            method: "POST",
            body: CronJobIDRequest(jobId: jobID, reason: reason)
        )
    }

    func resumeCron(jobID: String) async throws -> CronMutationResponse {
        try await send(
            endpoint: .cronResume,
            method: "POST",
            body: CronJobIDRequest(jobId: jobID, reason: nil)
        )
    }

    func cronStatus(jobID: String? = nil) async throws -> CronStatusResponse {
        // 4.4.10: /api/crons/status на сервере отсутствует — пустой статус
        // означает «ничего не выполняется», а не сбой.
        try await sendOrEmpty(endpoint: .cronStatus(jobID: jobID), method: "GET")
    }

    func cronOutput(jobID: String, limit: Int? = 5) async throws -> CronOutputResponse {
        try await send(endpoint: .cronOutput(jobID: jobID, limit: limit), method: "GET")
    }

    /// One page of a job's run history, newest first.
    ///
    /// Callers advance `offset` by the `limit` they passed, not by
    /// `response.runs.count`: see `CronRunHistoryResponse`.
    func cronHistory(jobID: String, offset: Int, limit: Int) async throws -> CronRunHistoryResponse {
        try await send(endpoint: .cronHistory(jobID: jobID, offset: offset, limit: limit), method: "GET")
    }

    /// One past run's full output. The GET twin of `runCron`'s POST on the same
    /// path.
    func cronRunDetail(jobID: String, filename: String) async throws -> CronRunDetailResponse {
        try await send(endpoint: .cronRunDetail(jobID: jobID, filename: filename), method: "GET")
    }
}

private struct CronCreateRequest: Encodable {
    let prompt: String
    let schedule: String
    let name: String?
    let deliver: String?
    let skills: [String]
    let model: String?
    let provider: String?
    let profile: String?
    let toastNotifications: Bool
}

private struct CronUpdateRequest: Encodable {
    let jobId: String
    let prompt: String?
    let schedule: String?
    let name: String?
    let deliver: String?
    let skills: [String]?
    let model: String?
    let provider: String?
    let profile: String?
    let toastNotifications: Bool?
}

private struct CronJobIDRequest: Encodable {
    let jobId: String
    let reason: String?
}

