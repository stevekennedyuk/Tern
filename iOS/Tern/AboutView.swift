import SwiftUI

/// Settings › About: who makes Tern, where to get help, and the open-source code it's built on.
struct AboutView: View {
    @State private var showAcknowledgements = false

    /// First published in 2026; from 2027 on this reads "© 2026–<this year>".
    static var copyright: String {
        let first = 2026
        let now = Calendar(identifier: .gregorian).component(.year, from: Date())
        let years = now > first ? "\(first)–\(now)" : "\(first)"
        return "© \(years) Steve Karmeinsky, NetTek Ltd."
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Text("Tern SSH").font(.title2.weight(.semibold))
                    Text("Version \(Bundle.main.versionString)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("A fast, modern SSH terminal for iPhone, iPad and iPhone Duo.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }

            Section("Made by") {
                LabeledContent("Author", value: "Steve Karmeinsky")
                LabeledContent("Published by", value: "NetTek Ltd, London")
                AboutLink("nettek.uk", systemImage: "globe", url: "https://nettek.uk/")
            }

            Section("Tern") {
                AboutLink("Tern on nettek.uk", systemImage: "safari", url: "https://nettek.uk/tern/")
                AboutLink("Source code on GitHub", systemImage: "chevron.left.forwardslash.chevron.right", url: "https://github.com/stevekennedyuk/Tern")
                AboutLink("Report a problem on GitHub", systemImage: "ladybug", url: "https://github.com/stevekennedyuk/Tern/issues")
            }

            Section {
                AboutLink("Help and support", systemImage: "questionmark.circle", url: "https://nettek.uk/tern/#support")
                AboutLink("Email support@nettek.uk", systemImage: "envelope", url: "mailto:support@nettek.uk?subject=Tern%20SSH%20\(Bundle.main.versionString)")
                AboutLink("Privacy policy", systemImage: "hand.raised", url: "https://nettek.uk/privacy/#tern")
                AboutLink("Terms", systemImage: "doc.text", url: "https://nettek.uk/terms/")
            } header: {
                Text("Help")
            } footer: {
                Text("Tern collects no data. It connects only to the servers you add, and your hosts and keys sync only through your own iCloud Keychain.")
            }

            Section {
                NavigationLink("Acknowledgements") { AcknowledgementsView() }
            } footer: {
                Text("Tern is open source under the MIT licence.\n\(Self.copyright)")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showAcknowledgements) { AcknowledgementsView() }
        #if DEBUG
        .task { if DemoMode.screen == "acknowledgements" { showAcknowledgements = true } }
        #endif
    }
}

/// A row that opens a web page or email, with the destination shown as a trailing arrow.
private struct AboutLink: View {
    let title: String
    let systemImage: String
    let url: URL

    init(_ title: String, systemImage: String, url: String) {
        self.title = title
        self.systemImage = systemImage
        self.url = URL(string: url)!
    }

    var body: some View {
        Link(destination: url) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                Image(systemName: url.scheme == "mailto" ? "envelope" : "arrow.up.right")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct AcknowledgementsView: View {
    private struct Credit: Identifiable {
        let name: String
        let what: String
        let licence: String
        let url: String
        var id: String { name }
    }

    private let credits: [Credit] = [
        Credit(name: "SwiftTerm", what: "Terminal emulation and display, by Miguel de Icaza", licence: "MIT", url: "https://github.com/migueldeicaza/SwiftTerm"),
        Credit(name: "SwiftNIO SSH", what: "The SSH protocol, by Apple", licence: "Apache 2.0", url: "https://github.com/apple/swift-nio-ssh"),
        Credit(name: "SwiftNIO", what: "Networking, by Apple", licence: "Apache 2.0", url: "https://github.com/apple/swift-nio"),
        Credit(name: "SwiftNIO Transport Services", what: "Network.framework support, by Apple", licence: "Apache 2.0", url: "https://github.com/apple/swift-nio-transport-services"),
        Credit(name: "Swift Crypto", what: "Cryptography, by Apple", licence: "Apache 2.0", url: "https://github.com/apple/swift-crypto"),
        Credit(name: "OpenSSH bcrypt_pbkdf and Blowfish", what: "Unlocking passphrase-protected keys, from OpenBSD's OpenSSH (Ted Unangst, Niels Provos)", licence: "ISC and BSD", url: "https://github.com/openssh/openssh-portable"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(credits) { credit in
                    Link(destination: URL(string: credit.url)!) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(credit.name).foregroundStyle(.primary)
                                Spacer()
                                Text(credit.licence).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(credit.what).font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .tint(.primary)
                }
            } footer: {
                Text("Thank you to the authors of these projects. Each one's licence is in its repository.")
            }
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}
