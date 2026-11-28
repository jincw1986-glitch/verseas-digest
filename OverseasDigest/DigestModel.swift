import Combine
import Foundation

@MainActor
final class DigestModel: ObservableObject {
    @Published private(set) var index: IssueIndex?
    @Published private(set) var issues: [String: DigestIssue] = [:]
    @Published private var archivedSectionNames: [IndexEntry: [String]] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var banner: String?
    @Published private(set) var refreshStatus: String?

    private let repository: DigestRepository

    init(repository: DigestRepository = .shared) {
        self.repository = repository
        index = repository.loadIndex()
        for entry in index?.issues ?? [] {
            if let issue = repository.loadIssue(entry) {
                issues[entry.date] = issue
                break
            }
        }
    }

    var latestIssue: DigestIssue? {
        index?.issues.lazy.compactMap { self.issues[$0.date] }.first
    }

    func refresh() async {
        if isRefreshing { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let previous = latestIssue
        refreshStatus = nil
        do {
            let fetched = try await repository.fetchIndex()
            guard let entry = fetched.issues.first else {
                banner = "线上目录暂时没有简报。"
                return
            }
            let latest = try await repository.fetchIssue(entry)
            try Task.checkCancellation()
            let cachedEditions = Set(issues.keys)
            issues[latest.date] = latest
            index = fetched
            banner = nil
            let changed = previous != latest
            refreshStatus = "\(changed ? "已更新" : "已是最新") · \(ChineseDate.string(from: latest.date))"
            if let previous, changed, latest.date >= previous.date {
                await ReminderSettings.notifyOfUpdate(date: latest.date)
            }
            for entry in fetched.issues.dropFirst() where cachedEditions.contains(entry.date) {
                if Task.isCancelled { return }
                do {
                    issues[entry.date] = try await repository.fetchIssue(entry)
                } catch {
                    if issues[entry.date] == nil, let local = repository.loadIssue(entry) {
                        issues[entry.date] = local
                    }
                }
            }
        } catch {
            if Task.isCancelled { return }
            if index == nil {
                index = repository.loadIndex()
            }
            if let index {
                for entry in index.issues where issues[entry.date] == nil {
                    if let local = repository.loadIssue(entry) {
                        issues[entry.date] = local
                    }
                }
            }
            banner = latestIssue == nil
                ? "刷新失败，未能读取线上简报。请检查网络后重试。"
                : "刷新失败，正在显示手机上保存的简报。"
        }
    }

    func reloadFromDisk() {
        repository.clearPictureMemory()
        archivedSectionNames.removeAll()
        let loaded = repository.loadIndex()
        index = loaded
        var next: [String: DigestIssue] = [:]
        if let loaded {
            for entry in loaded.issues {
                if let issue = repository.loadIssue(entry) {
                    next[entry.date] = issue
                }
            }
        }
        issues = next
    }

    func sectionNames(in entry: IndexEntry) -> [String]? {
        issues[entry.date]?.sections.map(\.name) ?? archivedSectionNames[entry]
    }

    func loadArchiveSections(_ entries: [IndexEntry]) async {
        var uncached: [IndexEntry] = []
        for entry in entries where sectionNames(in: entry) == nil {
            if let local = repository.loadIssue(entry) {
                archivedSectionNames[entry] = local.sections.map(\.name)
            } else {
                uncached.append(entry)
            }
        }

        // Fetch in small batches so a large archive doesn't start a request for every issue at once.
        let repository = repository
        for start in stride(from: 0, to: uncached.count, by: 4) {
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: (IndexEntry, [String]?).self) { group in
                for entry in uncached[start..<min(start + 4, uncached.count)] {
                    group.addTask {
                        let issue = try? await repository.fetchIssue(entry)
                        return (entry, issue?.sections.map(\.name))
                    }
                }
                for await (entry, names) in group {
                    if !Task.isCancelled, let names {
                        archivedSectionNames[entry] = names
                    }
                }
            }
        }
    }

    func openIssue(date: String) async {
        guard let entry = index?.issues.first(where: { $0.date == date }) else { return }
        if issues[date] == nil, let local = repository.loadIssue(entry) {
            issues[date] = local
        }
        let fresh: DigestIssue?
        do {
            fresh = try await repository.fetchIssue(entry)
        } catch {
            fresh = nil
        }
        if let fresh {
            issues[date] = fresh
        }
    }
}
