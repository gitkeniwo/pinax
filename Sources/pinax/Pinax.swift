import ArgumentParser
import CatalogCore
import Foundation

@main
struct Pinax: AsyncParsableCommand {
  static let usage = "pinax [--library <path>] <subcommand>"
  static let libraryHelp = "Library folder or .sqlite file to use."

  static let configuration = CommandConfiguration(
    commandName: "pinax",
    abstract: "Manage a self-hosted image catalog.",
    usage: usage,
    discussion: CLIExit.helpTable,
    version: PinaxVersion.current,
    subcommands: [
      Initialize.self,
      Migrate.self,
      BackendCommand.self,
      ProjectCommand.self,
      UploadCommand.self,
      AssetListCommand.self,
      AssetShowCommand.self,
      AssetURLCommand.self,
      ObjectCommand.self,
      OptimizeCommand.self,
      CompressCommand.self,
      GetCommand.self,
      NoteCommand.self,
      ArchiveCommand.self,
      UnarchiveCommand.self,
      DeleteCommand.self,
      FavoriteCommand.self,
      ExportCommand.self,
      TagCommand.self,
      LabelCommand.self,
      UsageCommand.self,
      OrphansCommand.self,
      ExternalsCommand.self,
      UsedInCommand.self,
      StatsCommand.self,
      RewriteMapCommand.self,
      RewriteCommand.self,
      RunsCommand.self,
      DoctorCommand.self,
      BackupCommand.self,
      RestoreCommand.self,
      ReindexCommand.self,
      MissingCommand.self,
      ImportCommand.self,
    ]
  )

  @Option(help: ArgumentHelp(Pinax.libraryHelp, valueName: "path"))
  var library: String?

  /// The database `--library` named, for `main`. Set while parsing, as the
  /// parser hands over the subcommand only.
  private static var libraryDatabase: URL?

  func validate() throws {
    guard let library else { return }
    // An unset shell variable must not mean the default library.
    guard !library.isEmpty else { throw ValidationError("--library needs a path.") }
    Self.libraryDatabase = DBLocation.databaseURL(inLibrary: library)
  }

  /// ArgumentParser's own `main`, except that a classified runtime error
  /// exits with its status from `CLIExit` and prints no usage, and as
  /// `CommandLineMessages` says.
  static func main() async {
    var parsed: ParsableCommand.Type?
    do {
      var command = try await asyncParseAsRoot(nil)
      parsed = type(of: command)
      // Whatever looks for the library looks there, so no command can miss it.
      if let libraryDatabase { setenv("PINAX_DB", libraryDatabase.path, 1) }
      if var asyncCommand = command as? AsyncParsableCommand {
        try await asyncCommand.run()
      } else {
        try command.run()
      }
    } catch {
      report(error, from: parsed)
    }
  }

  /// Exits for `error`; `command` is the one that was running, nil while
  /// still parsing.
  private static func report(_ error: Error, from command: ParsableCommand.Type?) -> Never {
    if let error = error as? ValidationError, let command,
      let message = CommandLineMessages.message(for: error, command: command)
    {
      FileHandle.standardError.write(Data((message + "\n").utf8))
      Foundation.exit(CLIExit.usage)
    }
    if exitCode(for: error) == .success,
      let help = CommandLineMessages.subcommandHelp(fullMessage(for: error))
    {
      print(help)
      Foundation.exit(0)
    }
    exit(withError: CLIExit.translated(error))
  }
}
