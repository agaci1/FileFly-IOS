import Foundation

// STEP 1 - Welcome the user
print("Welcome to FileFly")
print("Enter your FileRun HTTPS URL:")

guard let input = readLine(),
      let serverURL = URL(string: input.trimmingCharacters(
        in: .whitespacesAndNewlines
      )) else {
    print("Invalid server URL.")
    exit(1)
}

do {
    // STEP 2 - Authenticate through the browser
    let client = try await BrowserAuth.signIn(server: serverURL)

    print("Authentication successful!")

    // STEP 3 - Keep displaying the menu until the user exits
    while true {

        print("""

        ========== FileFly ==========
        1. List Files
        2. Upload File
        3. Delete File
        4. Exit
        =============================
        """)

        print("Select an option: ", terminator: "")

        guard let option = readLine() else {
            break
        }

        do {
            switch option {

            // STEP 4 - List remote files
            case "1":

                let files = try await client.listFiles()

                print("\nFiles and folders:")

                if files.isEmpty {
                    print("Folder is empty.")
                }

                for file in files {

                    if file.isDirectory {
                        print("[Folder] \(file.filename)")
                    } else {
                        print("[File] \(file.filename)")
                    }
                }

            // STEP 5 - Upload a local file
            case "2":

                print("Enter local file path:")

                guard let path = readLine() else {
                    continue
                }

                print("Enter remote folder path:")

                guard let folder = readLine() else {
                    continue
                }

                let fileURL = URL(
                    fileURLWithPath: (path as NSString).expandingTildeInPath
                )

                try await client.uploadFile(fileURL, to: folder)

                print("File uploaded successfully!")

            // STEP 6 - Move a remote file to trash
            case "3":

                print("Enter the full remote file path:")

                guard let remotePath = readLine(),
                      !remotePath.isEmpty else {
                    continue
                }

                print("Move \(remotePath) to trash? (y/n)")

                guard readLine()?.lowercased() == "y" else {
                    print("Operation cancelled.")
                    continue
                }

                try await client.moveToTrash(
                    remotePath: remotePath
                )

                print("File moved to trash!")

            // STEP 7 - Exit the application
            case "4":

                print("Exiting FileFly...")
                exit(0)

            default:
                print("Invalid option. Try again.")
            }

        } catch {
            print("Operation failed: \(error)")
        }
    }

} catch {
    print("Authentication failed: \(error)")
    exit(1)
}
