### Fixed

- After a server crash, a chat request that goes on shows the model the person's
  message and every tool call its turn had made. Before, the first request
  could carry only the last tool result, so a Keeper could repeat work it had
  finished and run a tool's effect twice. The same
  holds when the Memory writer had already read the part the crash left.
