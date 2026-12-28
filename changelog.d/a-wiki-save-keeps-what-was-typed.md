### Upgrade notes

- `PUT /api/v1/wiki/:slug` is gone. A program that saves wiki pages itself sends `Mutation.saveWikiPage`, whose answers lost four fields that said nothing more. `Query.wikiPage` answers `null` for a page that is not there, where it answered with an error. The terminal client of 0.92 cannot save a wiki page on a 0.93 server: install both. `docs/guides/upgrade-0.92-to-0.93.ko.md` has the details.

### Fixed

- A wiki text that the server did not save is no longer lost in the terminal client. The form stays open with it, and a text written in `$EDITOR` opens again with Ctrl+E, beside the page when that has changed meanwhile.
- A wiki page that was removed while you edited it is made again by the next save, in the dashboard and in the terminal client's form. Until now every save of it was refused.
