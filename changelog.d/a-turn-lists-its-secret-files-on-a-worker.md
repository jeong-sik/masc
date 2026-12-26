### Performance

- A Keeper's turn, a chat turn and a chat stream list the Keeper's secret files on a worker before they mask anything. The serving domain read the state of every one of those files itself each time a turn began, about half a millisecond on the main domain.
