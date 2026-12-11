// Licensed under GPL-3.0. See LICENSE.

import NookWeb
import SwiftUI
import WebKit

struct SiteExceptionEditor: View {
    let tabs: TabsController
    @Binding var saved: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Set<String>
    @State private var knownSites: Set<String> = []
    @State private var groups: Set<String> = []
    @State private var input = ""
    @State private var filter = ""
    @State private var loading = true

    init(tabs: TabsController, saved: Binding<Set<String>>) {
        self.tabs = tabs
        _saved = saved
        _draft = State(initialValue: saved.wrappedValue)
    }

    private var candidate: String? { QuitSite.domain(input) }

    private var conflict: String? {
        for site in draft {
            if let group = QuitSite.broaderGroup(for: site, in: groups) {
                return "WebKit groups \(site) under \(group). Remove this exception to avoid clearing a site you want to keep."
            }
        }
        return nil
    }

    private var sites: [String] {
        knownSites.union(saved).union(draft)
            .filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
            .sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keep cookies and site data").font(.title2.bold())
            Text("Checked sites keep their data across all regular Spaces. Include any separate sign-in providers you need.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Enter a domain or paste a URL", text: $input)
                    .onSubmit { addSite() }
                Button("Add", action: addSite).disabled(candidate == nil)
            }
            if !input.isEmpty {
                if let candidate {
                    Text(QuitSite.isExact(candidate) ? "Keep only \(candidate)" : "Keep \(candidate) and its subdomains")
                        .font(.callout)
                } else {
                    Text("Enter a full site address, such as example.com. Wildcards and public suffixes aren’t supported.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                TextField("Search sites", text: $filter)
                if loading { ProgressView().controlSize(.small) }
            }
            List(sites, id: \.self) { site in
                Toggle(site, isOn: Binding(
                    get: { draft.contains(site) },
                    set: { keep in
                        if keep { draft.insert(site) } else { draft.remove(site) }
                    }
                )).toggleStyle(.checkbox)
            }
            .overlay {
                if sites.isEmpty && !loading { Text("No matching sites").foregroundStyle(.secondary) }
            }
            Text(conflict ?? "Sites are grouped by domain, including subdomains. WebKit can group several addresses together, so they may share an exception.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Remove All") { draft.removeAll() }.disabled(draft.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Changes") {
                    saved = draft
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!input.isEmpty || conflict != nil || loading)
            }
        }
        .padding(20)
        .frame(width: 500, height: 520)
        .task {
            let ids = tabs.persistentStoreIDs
            for id in ids {
                knownSites.formUnion(QuitWebsiteData.savedCookieSites(at: Profile.sessionCookiesURL(for: id)))
            }
            let stores = ids.map { WKWebsiteDataStore(forIdentifier: $0) } + [.default()]
            for store in stores {
                let names = await QuitWebsiteData.sites(in: store)
                guard !Task.isCancelled else { return }
                groups.formUnion(names)
                knownSites.formUnion(names.compactMap(QuitSite.domain))
            }
            loading = false
        }
    }

    private func addSite() {
        guard let candidate else { return }
        draft.insert(candidate)
        input = ""
        filter = ""
    }
}
