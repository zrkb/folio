import Foundation
@testable import Folio

/// A tiny database with the same layout as the ones written by `evernote-backup`.
enum EvernoteFixture {
    /// "Groceries": two tasks, one image, one tag.
    private static let activeNote = "/Td6WFoAAATm1rRGAgAhARYAAAB0L+Wj4ANEAmBdAEABTnEnEYrhS0x1a0Pym0YjjSqpvIcx+kvyEdrFkBPWGWrLlAmbJUB33dvgQbKzKFEWoJefkXhWxYMHH6yZ1pvFjCxLG4Uo1b/tMtCtnsss33xfKCgiVYM9xCGePBwpWwkzKYkx19mCB0IUqNTeKMKYvVtnHATltbjvZtFjSlmWLYFC3vtkpvcgRU1c1zjOV67dQbew/Bkep7IbKWQh3Wqbwaso3vUiW8x/yt7O5h1BRkhzVOnrbT7oLZqUjXyK8OkIpgQ8xgEnBKgrBxmVMDpM9lQtaCrKXTVFqH0bqP5TBTk3H+3CfmubS6xphUaGk7jP/ZNmIrXHnWmWLFtDwZkVewbJgh6juK5Lk4FNBUqCtusnY7NKf+1/HRmZEE5aiG1VgdG+grxK30Z2gaijBqZI+h32mJOjEUYeIeYez9Tjn0jfaXwgJwdGE1qWELxMHbUvD1x7Ens0wmcalUGYxaLoyua+QTPhoLjU9lQ4HTtxo7Du1ghbJdxMWpdP0AWyi0uAC5oylk9syDNkFAFIuag0JMsNgRiQPlriCHpWWadWFN/FgU5zVOiKzBy3/oF3Yc1xQQGOmmqmKPqt2KH1C5Nmv7K1oCTNSEKbNN1gOi3cS2UFHfNBoN+z+dzSCUe5aJqfrCphfQWg4rlkAlcdAdHbflNZ2LVLv/3RRA548XSwpCY0PZpQ0bGsa1CnHwilw5hQA4L982tQqQ73uCHjuL1fxEIf0KYC8q7v5rY84O0nCcsX6omN8aKwbkowIZnawQydX7rk7mopqvKw+UITk10qm0ka2JNa8am9HjMlI8gAANC7YP9ID8IQAAH8BMUGAAD5yZsRscRn+wIAAAAABFla"
    /// "Old": deleted in Evernote.
    private static let deletedNote = "/Td6WFoAAATm1rRGAgAhARYAAAB0L+Wj4AGCAShdAEABTnVHB6VFKHsIWvDEH8O0HHRr/xOBCpyMGd1kwUMu9kWelnJt1syhvmFYiCDQAILckL47qb2jng+vQ41IGwGXMUsVGZd7WteIeNWdW/HROe5vE9CC2AskUC/bHGemU7KlOY3p8tHVEEKfqvy0TEgmqqiBLZiuDfeJdKn70rcKa6MaaC+NrqQJyFWjpCGiwNMyT6DzQrkyEWg3O3qcjT+7nM3mtBx4ry1UKxmwZ1aZgpw+J5wk8bKEuYhd63PYPCGLFtRdoS8XY2OFSaVIhQGQHziimyABYAUPHrNINFRBezEx+ZjvOJcJ4IxbWcKi6G8slJXPQM3Nc0jNFZv7+Z5MMOw6AfOEY/KEGSFjBxmOHqRBpaXOEc+ObAPLRZeohV6nxQyxhNLZAERiTaH7xsJZAAHEAoMDAACTfEbOscRn+wIAAAAABFla"

    static func write(to url: URL) throws {
        let connection = try SQLiteConnection(url: url)
        try connection.executeScript("""
            CREATE TABLE notebooks (guid TEXT PRIMARY KEY, name TEXT, stack TEXT);
            CREATE TABLE notes (guid TEXT PRIMARY KEY, title TEXT, notebook_guid TEXT, is_active BOOLEAN, raw_note BLOB);
            INSERT INTO notebooks VALUES ('book-1', 'Home', NULL);
            """)
        for (guid, blob) in [("note-1", activeNote), ("note-2", deletedNote)] {
            try connection.execute(
                "INSERT INTO notes VALUES (?, 'Title', 'book-1', 1, ?)", [guid, Data(base64Encoded: blob) ?? Data()])
        }
        try connection.execute("INSERT INTO notes VALUES ('note-3', 'Broken', 'book-1', 1, ?)", [Data([1, 2, 3])])
    }
}

/// Temporary library folder removed when the test ends.
final class TemporaryLibrary {
    let location: LibraryLocation

    init() throws {
        location = LibraryLocation(root: .temporaryDirectory.appending(path: "folio-\(UUID().uuidString)", directoryHint: .isDirectory))
        try location.prepare()
    }

    deinit { try? FileManager.default.removeItem(at: location.root) }

    var attachments: AttachmentStore { AttachmentStore(folder: location.attachments) }
    func database() throws -> NoteDatabase { try NoteDatabase(url: location.database) }
}
