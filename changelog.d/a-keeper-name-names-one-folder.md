### Upgrade notes

- Before stopping the old server, run the new `masc-deployment-preflight-helper validate-keeper-names --base-path <workspace>`. It lists refused names from declarations, metadata and Keeper directories without changing any of them. If it cannot list the workspace, it exits with an error and gives no list. Check patch references separately.
- Some names are no longer taken for a Keeper: `docker`, `base`, `webhook-keepers`, `lane-webhooks`, `tenants`, `corps`, a name longer than 64 bytes (128 before), a name that starts with a dot, and one that reads as a file of another Keeper, such as `foo.json`. A Keeper with such a name is not listed and does not run, and the server does not start while the folder that records the work sent to it is still there. Before you update, follow `docs/guides/upgrade-0.91-to-0.92.ko.md`. It has a command that lists these Keepers, and says what to do while the old version runs.
- Do not delete such a Keeper in the dashboard of the old version: the folder of its name can also hold files of others. Take the logins off it before the update, because the new version refuses the name there too.
- A patch is refused as a whole when a cable, a `[[walks]]` entry or an `[[outside_text]]` rule in it names a Keeper that cannot exist. A name with a capital letter is one of these. The Patchbay screen says why, and the patch works again when the name is mended. Until then a Slack or Discord conversation of another Keeper that the same patch carries stops too, and while such a name is in an `[[outside_text]]` rule, every Keeper asks for approval more often.
- An agent that is not a Keeper and has a capital letter in its name can no longer submit `artifact:` files as Task evidence. It can use `note:` and `board:` references, or submit under a lowercase name.
- `masc_keeper_sandbox_stop` refuses an empty or null `name`, and `masc_keeper_status` a blank one. Leave `name` out to stop the containers of every Keeper, or to ask about the calling Keeper.

### Fixed

- A Keeper can no longer have the name of a folder that others use. One called `docker` had the work folders of other Keepers for its own, and deleting it deleted them.
- `masc_keeper_sandbox_stop` with an empty name no longer stops the containers of every Keeper.
- A Keeper can no longer be made with a name under which every Task claim and every Board post is refused.
- `masc_keeper_status` checks the name before it opens any file. Its answer could hold text that was not of a Keeper's record.
- An event for a Keeper that cannot exist is no longer sent again without end while later events of the same source wait behind it.
- Deleting an agent leaves the record of another agent whose name differs only in capital letters. When the record cannot be read and may be the other's, nothing is deleted and the answer says so.

### Changed

- The dashboard, the TUI, the tools, patches and the SSH bootstrap hold a Keeper's name to one rule and say why they refuse one.
- A person's own Keeper that already has such a name goes on working. Only a new one is refused.
- A stored row with a refused name does not stop other Keepers. A shared folder shows its grant, which lets nobody in and can be revoked. A model assignment can be put back to the default, and a preset is restored without it. A draft opens with the mention as plain text. A file of secrets from another server is refused only in that row.

### Internal

- The names of the folders beside the Keepers' folders are read from the modules that make them.
- The run of a Task review has a shorter name. Reviews started before and old verdicts are still read.
