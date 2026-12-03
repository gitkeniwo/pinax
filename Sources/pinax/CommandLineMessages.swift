import ArgumentParser

/// Where ArgumentParser's own messages differ from what `pinax` prints: a
/// `ValidationError` thrown while a command runs is given that command's usage
/// rather than the root's, and a subcommand's help lists `--library` instead
/// of `--version`.
enum CommandLineMessages {
  /// The command names from the root to `command`, or nil for a command that
  /// is not in the tree.
  static func path(
    to command: ParsableCommand.Type, from node: ParsableCommand.Type = Pinax.self
  ) -> [String]? {
    let name = node._commandName
    if node == command { return [name] }
    for child in node.configuration.subcommands {
      if let rest = path(to: command, from: child) { return [name] + rest }
    }
    return nil
  }

  /// What ArgumentParser prints for a `ValidationError` thrown by `validate()`
  /// of `command`, or nil for a command that is not in the tree.
  static func message(
    for error: ValidationError, command: ParsableCommand.Type
  ) -> String? {
    guard let path = path(to: command) else { return nil }
    // Continuation lines of a long usage line up under the first.
    let usage = Pinax.usageString(for: command)
      .split(separator: "\n", omittingEmptySubsequences: false)
      .joined(separator: "\n       ")
    return """
      Error: \(error.message)
      Usage: \(usage)
        See '\(path.joined(separator: " ")) --help' for more information.
      """
  }

  /// A subcommand's help with `--library` where ArgumentParser lists
  /// `--version`, or nil for any other text. The root parses both, wherever
  /// on the command line they are.
  static func subcommandHelp(_ text: String) -> String? {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    // A command without an abstract has its usage on the first line.
    guard let usage = lines.first(where: { $0.hasPrefix("USAGE: pinax ") }),
      usage != "USAGE: \(Pinax.usage)"
    else { return nil }
    return lines.map {
      $0.split(separator: " ") == ["--version", "Show", "the", "version."]
        ? "  --library <path>        \(Pinax.libraryHelp)" : String($0)
    }.joined(separator: "\n")
  }
}
