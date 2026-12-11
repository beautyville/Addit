import SwiftUI
import SwiftData

struct CreateAlbumView: View {
    let onCreate: (Album) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(CloudServiceRouter.self) private var cloudRouter
    @Environment(CloudAuthCoordinator.self) private var authService

    private var driveService: any CloudDriveService {
        cloudRouter.activeService
    }

    @State private var selectedSource: FolderSource = .personal
    @State private var showNamePrompt = false
    @State private var newFolderName = "New Album"
    @State private var isCreating = false
    @State private var errorMessage: String?
    /// Where the album goes, chosen before its name is asked for. The prompt
    /// hands it to its save rather than having that read it back from state.
    @State private var placement: Placement?

    /// The folder a new album is created in, and whether to star it there
    /// (it was picked from the Starred tab).
    private struct Placement {
        let parentId: String
        let markStarred: Bool
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Source", selection: $selectedSource) {
                    ForEach(FolderSource.availableCases(for: driveService), id: \.self) { source in
                        Text(source.rawValue).tag(source)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                ParentFolderBrowserView(
                    folderId: nil,
                    folderName: selectedSource.rawValue,
                    source: selectedSource,
                    onSelectParent: askForName(parentId:markStarred:)
                )
                .id(selectedSource)
            }
            .flatSlideNavigation()
            .navigationDestination(for: DriveItem.self) { folder in
                ParentFolderBrowserView(
                    folderId: folder.id,
                    folderName: folder.name,
                    source: selectedSource,
                    onSelectParent: askForName(parentId:markStarred:)
                )
            }
            .navigationTitle("Choose Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        // Our own popup, not an `.alert` with a `TextField`: an alert's
        // buttons fire for a finger that drags onto them, so selecting the
        // name and sliding past the field's edge hit Cancel. See `PromptSheet`.
        .prompt(
            "New Album",
            isPresented: $showNamePrompt,
            presenting: placement,
            placeholder: "Album name",
            text: $newFolderName,
            saveTitle: "Create"
        ) { placement in
            Task {
                await createFolder(
                    name: newFolderName,
                    inParent: placement.parentId,
                    markStarred: placement.markStarred
                )
            }
        }
        .alert("Error", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .disabled(isCreating)
        .overlay {
            if isCreating {
                Color.black.opacity(0.1).ignoresSafeArea()
                LoadingIndicator(label: "Creating...")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    /// The location browser's + : the album goes in `parentId`, and its name
    /// comes up in the prompt as "New Album", selected, ready to overtype.
    private func askForName(parentId: String, markStarred: Bool) {
        placement = Placement(parentId: parentId, markStarred: markStarred)
        newFolderName = "New Album"
        showNamePrompt = true
    }

    private func createFolder(name: String, inParent parentId: String, markStarred: Bool) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        isCreating = true
        defer { isCreating = false }

        do {
            // Create folder in Drive
            let folder = try await driveService.createFolder(name: trimmedName, inParent: parentId)

            // Star the new folder if the user picked the Starred tab
            if markStarred {
                try? await driveService.setStarred(fileId: folder.id, starred: true)
            }

            // Initialize .addit-data with empty tracklist
            let metadata = AdditMetadata(tracklist: [])
            let data = try JSONEncoder().encode(metadata)
            _ = try await driveService.createFile(
                name: ".addit-data",
                mimeType: "application/json",
                inFolder: folder.id,
                data: data
            )

            // Create local Album record
            let existingAlbums = (try? modelContext.fetch(FetchDescriptor<Album>())) ?? []
            let nextOrder = (existingAlbums.map(\.displayOrder).max() ?? -1) + 1

            let album = Album(
                googleFolderId: folder.id,
                name: folder.name,
                trackCount: 0,
                canEdit: true,
                isFolderOwner: true,
                displayOrder: nextOrder,
                // Stamp with the provider the folder was created in —
                // this is what routes every subsequent API call for it.
                storageSource: authService.activeProvider.storageSource
            )
            if let email = authService.userEmail {
                album.accountId = AccountManager.storageIdentifier(for: email)
            }
            modelContext.insert(album)
            try modelContext.save()

            dismiss()

            // Small delay to let the sheet dismiss before opening the editor
            try? await Task.sleep(for: .milliseconds(300))
            await MainActor.run {
                onCreate(album)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Parent Folder Browser

/// A folder browser for choosing WHERE to create a new folder.
/// Similar to FolderBrowserView but shows a "Create Here" button instead of "Add to Library".
struct ParentFolderBrowserView: View {
    let folderId: String?
    let folderName: String
    let source: FolderSource
    var buttonLabel: String = "Create Here"
    var buttonIcon: String = "plus"
    /// Whose cloud to browse. `nil` means the active account, which is what
    /// every flow wants except "Duplicate to…", where the destination provider
    /// is chosen explicitly and may not be the active one.
    var provider: AccountProvider? = nil
    /// Callback receives the destination parent id and whether the new folder
    /// should be marked as starred (true when the user is at the root of the
    /// Starred tab — since "Starred" is a flag, not a real parent folder).
    let onSelectParent: (_ parentId: String, _ markStarred: Bool) -> Void

    @Environment(CloudServiceRouter.self) private var cloudRouter
    private var driveService: any CloudDriveService {
        guard let provider else { return cloudRouter.activeService }
        return cloudRouter.service(for: provider.storageSource)
    }
    @State private var subfolders: [DriveItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    private var isRoot: Bool { folderId == nil }

    /// Returns the parent folder ID for creating a new folder, or nil if creation isn't allowed here.
    /// At root level: allowed for Personal/Starred (using "root"), not for Shared.
    /// Inside a folder: always allowed using the folder's ID.
    private var createParentId: String? {
        if let folderId {
            return folderId
        }
        // At root level — only Personal and Starred can create at Drive root
        if source == .personal || source == .starred {
            return "root"
        }
        return nil
    }

    /// New folders should be starred when the user explicitly chose the Starred
    /// tab's root as the destination. "Starred" isn't a real parent folder — it's
    /// a boolean flag on the file — so we star it after creating.
    private var shouldStar: Bool {
        isRoot && source == .starred
    }

    var body: some View {
        Group {
            if isLoading {
                LoadingIndicator(label: "Loading...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView(
                    "Error",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if subfolders.isEmpty {
                if isRoot {
                    ContentUnavailableView(
                        source.emptyTitle,
                        systemImage: source.icon,
                        description: Text(source.emptyDescription)
                    )
                } else {
                    ContentUnavailableView(
                        "No Subfolders",
                        systemImage: "folder",
                        description: Text("You can still create a new album here")
                    )
                }
            } else {
                List {
                    Section(isRoot ? "Folders" : "Subfolders") {
                        ForEach(subfolders) { folder in
                            NavigationLink(value: folder) {
                                Label(folder.name, systemImage: "folder.fill")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(isRoot ? "" : folderName)
        .navigationBarTitleDisplayMode(isRoot ? .inline : .large)
        .toolbar {
            if !isLoading, let parentId = createParentId {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onSelectParent(parentId, shouldStar)
                    } label: {
                        Label(buttonLabel, systemImage: buttonIcon)
                    }
                }
            }
        }
        .task {
            await loadFolders()
        }
    }

    private func loadFolders() async {
        isLoading = true
        errorMessage = nil

        do {
            if isRoot {
                let response: DriveFileListResponse
                switch source {
                case .personal:
                    response = try await driveService.listFolders()
                case .starred:
                    response = try await driveService.listStarredFolders()
                case .shared:
                    response = try await driveService.listSharedFolders()
                }
                subfolders = response.files
            } else {
                let response = try await driveService.listSubfolders(inFolder: folderId!)
                subfolders = response.files
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }
}
