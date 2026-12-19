import Foundation
import GPhotoBridge
import USBLink

// Replies use a private copy of stdout, so stray prints from libraries cannot corrupt them.
let replies = FileHandle(fileDescriptor: dup(STDOUT_FILENO))
dup2(STDERR_FILENO, STDOUT_FILENO)

// If the app dies during a request, the helper must still get to close the camera.
signal(SIGPIPE, SIG_IGN)

// The finished app brings its own camera driver. Without it, as in tests, the installed libgphoto2 is used.
if let folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appending(path: "PlugIns"),
   FileManager.default.fileExists(atPath: folder.path) {
    setenv("CAMLIBS", folder.appending(path: "camlibs").path, 1)
    setenv("IOLIBS", folder.appending(path: "iolibs").path, 1)
}

let session = GPhotoSession()
// Ends when the app closes the pipe, also if the app crashes.
while let (request, _) = try? HelperFraming.read(HelperRequest.self, from: .standardInput) {
    let (reply, payload) = session.handle(request)
    do { try HelperFraming.write(reply, payload: payload, to: replies) } catch { break }
}
session.close()
