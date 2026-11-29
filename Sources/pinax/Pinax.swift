import ArgumentParser
import CatalogCore
import Foundation

@main
struct Pinax: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "pinax",
    abstract: "Manage a self-hosted image catalog.",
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

  /// ArgumentParser's own `main`, except that a classified runtime error
  /// exits with its status from `CLIExit` and prints no usage, and as
  /// `CommandLineMessages` says.
  static func main() async {
    var parsed: ParsableCommand.Type?
    do {
      var command = try await asyncParseAsRoot(nil)
      parsed = type(of: command)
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
      let help = CommandLineMessages.hidingVersion(inSubcommandHelp: fullMessage(for: error))
    {
      print(help)
      Foundation.exit(0)
    }
    exit(withError: CLIExit.translated(error))
  }
}
