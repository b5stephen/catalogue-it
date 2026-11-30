//
//  SyncDiagnosticsView.swift
//  catalogue-it
//

import CloudKit
import SwiftData
import SwiftUI

// MARK: - Sync Diagnostics View

/// What the sync status bar opens: a plain explanation first, with the technical report folded
/// away for the user to copy or email. Nothing user-authored appears in the report — record ids
/// are UUIDs and `CD_…` tokens are schema names — so it's safe to send.
struct SyncDiagnosticsView: View {
    let problem: SyncProblem

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var reports: [SyncFailureReport] = []
    @State private var largestFields: [String: Int] = [:]
    @State private var counts: [(String, Int)] = []
    @State private var copied: CopyTarget?
    @State private var showingDetails = false

    private static let supportAddress = "help@etched.dev"
    /// Keeps the mailto URL a sane length; the newest failures are the ones that matter.
    private static let emailedReportLimit = 5

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    explanation
                    actions
                    DisclosureGroup("Technical Details", isExpanded: $showingDetails) {
                        technicalDetails
                            .padding(.top, 8)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("iCloud Sync")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear(perform: reload)
    }

    // MARK: - Explanation

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: "exclamationmark.icloud")
                .font(.title3.bold())
                .foregroundStyle(.orange)

            Text(problem.summary)

            Text(advice)
                .foregroundStyle(.secondary)

            Text("Error: \(problem.errorCode)")
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var title: LocalizedStringKey {
        switch problem {
        case .storageFull: "iCloud Storage Is Full"
        case .rejected: "Some Changes Can't Sync"
        case .other: "iCloud Sync Paused"
        }
    }

    private var advice: LocalizedStringKey {
        switch problem {
        case .storageFull:
            // The iPad app on a Mac compiles as iOS, so only a runtime check finds it.
            if ProcessInfo.processInfo.isiOSAppOnMac {
                "Everything is still saved on this Mac, but your other devices won't see new changes. Free up space or upgrade your plan in System Settings › Apple Account › iCloud, and syncing resumes on its own."
            } else {
                "Everything is still saved on this device, but your other devices won't see new changes. Free up space or upgrade your plan in Settings › your name › iCloud, and syncing resumes on its own."
            }
        case .rejected:
            "Everything is still saved on this device, but your other devices won't see these changes. This needs a fix on our side, so please email us the details."
        case .other:
            "Everything is still saved on this device. If this keeps happening, please email us the details."
        }
    }

    // MARK: - Actions

    private enum CopyTarget { case errorCode, report }

    private var actions: some View {
        // Stacks at large text sizes rather than truncating.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { actionButtons }
            VStack(alignment: .leading, spacing: 12) { actionButtons }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if problem != .storageFull, let supportURL {
            Link(destination: supportURL) {
                Label("Email Support", systemImage: "envelope")
            }
            .buttonStyle(.borderedProminent)
        }
        // Just the code: it's what people paste into a search.
        copyButton("Copy Error Code", target: .errorCode, text: problem.errorCode)
    }

    private func copyButton(_ title: LocalizedStringKey, target: CopyTarget, text: @autoclosure @escaping () -> String) -> some View {
        Button(copied == target ? "Copied" : title, systemImage: copied == target ? "checkmark" : "doc.on.doc") {
            copyToPasteboard(text())
            copied = target
        }
        .buttonStyle(.bordered)
    }

    private var supportURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Self.supportAddress
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Catalogue-It iCloud sync: \(problem.errorCode)"),
            URLQueryItem(name: "body", value: "\n\n" + plainText(reportLimit: Self.emailedReportLimit)),
        ]
        return components.url
    }

    // MARK: - Technical Details

    private var technicalDetails: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("BUILD") {
                line("Version", BuildEnvironment.versionString)
                line("CloudKit", BuildEnvironment.cloudKitEnvironment)
                line("Captured", Self.timestamp.string(from: .now))
            }

            section("STORE") {
                ForEach(counts, id: \.0) { name, count in
                    line(name, "\(count)")
                }
            }

            section("OVERSIZED FIELDS") {
                if largestFields.isEmpty {
                    // A negative result that matters: it rules out the per-record size limit.
                    Text("None ≥ \(SyncDiagnostics.fieldSizeThreshold / 1024) KB observed")
                        .font(Self.mono)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(largestFields.sorted(by: { $0.value > $1.value }), id: \.key) { name, bytes in
                        line(name, "\(bytes / 1024) KB max")
                    }
                }
            }

            section("SYNC FAILURES") {
                if reports.isEmpty {
                    Text("None recorded")
                        .font(Self.mono)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(reports) { report in
                        reportBlock(report)
                    }
                }
            }

            copyButton("Copy Report", target: .report, text: plainText())
        }
        .textSelection(.enabled)
    }

    // MARK: - Blocks

    @ViewBuilder
    private func reportBlock(_ report: SyncFailureReport) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(Self.timestamp.string(from: report.date))  \(report.eventType)")
                .font(Self.mono.bold())
            Text(report.outerCode + (report.partialCount > 1 ? " · \(report.partialCount) records" : ""))
                .font(Self.mono)
                .foregroundStyle(.orange)

            ForEach(report.buckets) { bucket in
                Text("  \(bucket.count)× \(bucket.code) on \(bucket.recordType)")
                    .font(Self.mono)
                if !bucket.schemaTokens.isEmpty {
                    Text("    fields: \(bucket.schemaTokens.joined(separator: ", "))")
                        .font(Self.mono)
                        .foregroundStyle(.red)
                }
                if !bucket.sampleMessage.isEmpty {
                    Text("    \(bucket.sampleMessage)")
                        .font(Self.mono)
                        .foregroundStyle(.secondary)
                }
            }

            if report.userFacingMessage == nil {
                // Otherwise the screen seems to report failures the app hid on purpose.
                Text("  (not surfaced to the user — self-resolving or account state)")
                    .font(Self.mono)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func line(_ label: String, _ value: String) -> some View {
        Text("\(label): \(value)")
            .font(Self.mono)
    }

    private static let mono = Font.system(.caption, design: .monospaced)

    private static let timestamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    // MARK: - Data

    private func reload() {
        reports = SyncDiagnostics.reports
        largestFields = SyncDiagnostics.largestFields
        counts = [
            ("Catalogues", count(for: Catalogue.self)),
            ("Items", count(for: CatalogueItem.self)),
            ("Field definitions", count(for: FieldDefinition.self)),
            ("Field values", count(for: FieldValue.self)),
            ("Photos", count(for: ItemPhoto.self)),
        ]
    }

    private func count<T: PersistentModel>(for _: T.Type) -> Int {
        (try? modelContext.fetchCount(FetchDescriptor<T>())) ?? 0
    }

    // MARK: - Copy

    private func plainText(reportLimit: Int? = nil) -> String {
        var out = ["Catalogue-It sync diagnostics"]
        out.append("Error: \(problem.errorCode)")
        out.append("Version: \(BuildEnvironment.versionString)")
        out.append("CloudKit: \(BuildEnvironment.cloudKitEnvironment)")
        out.append("Captured: \(Self.timestamp.string(from: .now))")
        out.append("")
        out.append(counts.map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
        out.append("")
        out.append("Oversized fields:")
        out.append(largestFields.isEmpty
            ? "  none ≥ \(SyncDiagnostics.fieldSizeThreshold / 1024) KB"
            : largestFields.sorted { $0.value > $1.value }.map { "  \($0.key): \($0.value) bytes" }.joined(separator: "\n"))
        out.append("")
        out.append("Failures:")
        if reports.isEmpty {
            out.append("  none recorded")
        }
        for report in reports.prefix(reportLimit ?? reports.count) {
            out.append("  [\(Self.timestamp.string(from: report.date))] \(report.eventType) — \(report.outerCode) · \(report.partialCount) record(s)")
            for bucket in report.buckets {
                out.append("    \(bucket.count)× \(bucket.code) on \(bucket.recordType)")
                if !bucket.schemaTokens.isEmpty {
                    out.append("      fields: \(bucket.schemaTokens.joined(separator: ", "))")
                }
                if !bucket.sampleMessage.isEmpty {
                    out.append("      \(bucket.sampleMessage)")
                }
            }
        }
        return out.joined(separator: "\n")
    }

    private func copyToPasteboard(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

// MARK: - Preview

#Preview {
    SyncDiagnosticsView(problem: .rejected(code: .serverRejectedRequest))
}

#Preview("Storage full") {
    SyncDiagnosticsView(problem: .storageFull)
}
