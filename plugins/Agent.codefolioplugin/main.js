function run(command, args, host) {
  switch (command) {
    case "search_snippets": return host.search(args.query);
    case "read_snippet": return host.read(args.partID);
    default: throw new Error("Unknown command");
  }
}
