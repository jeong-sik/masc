# Checkpoint Purge Runbook

This runbook covers the Dashboard action and
`masc-checkpoint-purge` (#25537): the deterministic reduction of a stopped
keeper's canonical agent core checkpoint. No LLM is involved at any step.

## What the tool does

Two closed rules. Neither removes a message:

| Rule | Action | Never touches |
|---|---|---|
| Reasoning strip | removes unsigned `Thinking`/`ReasoningDetails` blocks from assistant messages; a message the strip would leave empty is kept as it was | signed thinking, `RedactedThinking` (byte-exact replay contract) |
| Tool-result clear | replaces successful `ToolResult` content in closed tool cycles with a fixed marker | `tool_use_id` pairing, typed outcome, failed results |

Every `User` and `Assistant` message opens an atom. The turn-boundary log,
the Librarian position, the Librarian working state and the request front
name a place by its atom number and the digest of the message that opens
that atom, so these pass through byte-exact:

- the last 20 messages, the last atom whole, and the structural protected
  suffix;
- the opening message of each atom a `Turn_ended` line of the trace names;
- everything ahead of the end of a Librarian working state that fits the
  history. The request sends the working state in place of those atoms, so
  leaving them costs disk only.

The tool reads the turn-boundary log and the working state for this. It does
not read the Librarian position: a position names the last atom or the atom
a completed turn ended on, and the first two rules keep both.

After the rewrite the tool checks the atom count, each kept opening message
and the working state, and installs nothing if any of them moved. A
structurally broken checkpoint is recovered: the offending cycle and
everything after it are dropped, and the report says how many messages that
cost. `session_id`/`turn_count` are unchanged, so the save lands as an
equal-watermark re-save through the locked validated store.

The keeper's Memory writer reads from the head what its turn log has not
named yet (RFC librarian-call-only-proposes §5.6). A purge that drops
nothing rewrites only the messages the turn log's last unit counts, and
every message after them passes through byte-exact; the CLI report's
`turn log:` line says where that starts. A recovery first writes the turn
log line that names everything the head holds, then installs. A purge that
changes nothing installs nothing and backs nothing up.

When the head was replaced since the turn log's last line (it is on another
trace, or holds fewer closed messages than that line counts), no message is
below the mark: the report shows `turn log: names the messages below 0`, and
a purge that drops nothing changes nothing. The keeper's next turn writes the
lines that name the head's messages; stop the keeper after that turn and
purge again.

## Procedure

### Dashboard

1. Sign in as a workspace administrator and open an operator Keeper's chat.
   Select **Debug 열기** or press Ctrl+. or ⌘. On a phone, scroll to the
   start of the chat, open **표시**, then select **디버그 열기**.
   Personal Keepers and shared read-only workspaces have no cleanup button.
2. In **컨텍스트** → **체크포인트 · 초기화**, select **정리 미리보기**.
   Check the message count, the cut at any broken tool cycle and the number
   of archived heads to delete. This includes the copy of the current head
   that the inventory hides. **The backup does not restore these entries.**
3. A registered Keeper can be previewed. To apply, stop it completely and
   preview again. Pausing alone is insufficient. If nothing would change,
   there is no write or archive deletion.
4. Type the displayed Keeper name and select **백업 후 청소**.
   Under the lifecycle lock used by boot, the server recomputes the preview
   before writing a recovery line. A changed checkpoint, rewrite result or
   archive requires a new preview. It checks again if it closed an open turn.
   It writes and reads back the current checkpoint and its objects before
   installing against the exact source reference. The backup is
   `<base-path>/artifacts/checkpoint-purge-backups/backups-checkpoint-purge-<trace>-<source sha256>/`.
5. Keep the displayed backup directory until the Keeper completes a healthy
   turn. If a warning says the archive changed during installation, the
   installed checkpoint remains in place and the new selection is left alone.
   If the response was lost, inspect the current checkpoint and backup before
   deciding whether to run another preview.

The dashboard posts `preview_purge` to
`/api/v1/keepers/<keeper>/checkpoints`. Only a stopped Keeper with a change
gets a `preview_id`. The dashboard submits `apply_previewed_purge` with that
id. A malformed id returns 400. A stale plan or registered Keeper returns 409.
The id describes the reviewed data and grants no access. Both requests use
the same operator session checks. The terminal's explicit `apply_purge`
command operates on the current head without a dashboard preview.

For a structural recovery, the server closes open messages and records
`Reset` before replacing the checkpoint. A backup conflict at this stage
leaves the messages in place, closed, and the line in the log. Keep the
existing backup and check the conflict before another attempt.

### CLI

1. **Confirm the keeper is stopped.** `masc_keeper_list` — the keeper must
   not be `active`/`keepalive_running`. A live keeper's next save overwrites
   the purge. (`masc_keeper_down <name>` if needed; restart is an operator
   decision.)
2. **Dry-run first.** Always. The keeper's meta names the trace; pass
   `--trace <trace-id>` only to have the tool refuse when the keeper is on
   another trace. The checkpoint's own `agent_name` is the agent's runtime
   id, not the keeper, so the tool never reads it. The report names the workspace and shows
   per-rule counts and the byte delta; a second dry-run after an apply must show all zeros
   (fixpoint).

   ```sh
   masc-checkpoint-purge --keeper <keeper-name> --base <base-path>
   ```
3. **Apply.** The tool writes a byte-exact backup before saving
   (see [Backup and rollback](#backup-and-rollback)):

   ```sh
   masc-checkpoint-purge --keeper <keeper-name> --base <base-path> --apply
   # backup: <base-path>/artifacts/checkpoint-purge-backups/backups-checkpoint-purge-<trace>-<ts>Z
   ```
4. **Verify fixpoint.** Re-run the dry-run; expect `+0.0%` and zero rule
   counts.
5. **Keep the backup** until the keeper has completed at least one healthy
   turn after restart.

### Backup and rollback

The canonical checkpoint is a small head, `<session>/<trace>.json`, and the
messages are objects it names under `<session>/objects/<aa>/<sha256>`.
The backup copies the head and every object it names, byte for
byte, at the same relative paths:

```text
backups-checkpoint-purge-<trace>-<…>/
  <trace>.json
  objects/<aa>/<sha256>
```

Rollback, with the server stopped, copies the backup's contents over the
session directory:

```sh
cp -R <backup-dir>/. <session-dir>/
```

The objects are named by their digest, so copying one that is already there
writes the same bytes. Copying `<trace>.json` alone is not a rollback: a
head reads only with its objects.

An apply also deletes the session's history archive entries
(`agent-core-snapshot-*.json`). They are heads of the checkpoint before the
purge, and while one is there the object sweep keeps the content the
purge removed. The backup holds only the canonical head and
its objects, so a rollback does not bring the archive entries back; the
dashboard's checkpoint list fills again as the keeper saves.

## What the tool refuses (and what to do)

| Refusal | Why | What to do |
|---|---|---|
| Keeper still registered | a live keeper's next save overwrites the purge | stop it completely, preview again |
| An archive head cannot be read | The dashboard and the terminal's `apply_purge` cannot verify the entire set of files to remove | Check the named file and access to the session directory. Preserve the original and restore a readable copy before retrying. The offline CLI uses its own archive policy. |
| the keeper's turn log, or the head it is compared with, does not read | which messages the Memory writer still reads from the head is unknown; it is never taken as "no turn log" | leave both files untouched and report the keeper and the error |
| structural validation fails even with its break set aside | the write boundary admitted a history recovery cannot cut back to a sound prefix (#25443) | leave the file untouched and record the trace and error in #25443 |

## After a recovery

A recovery ends the history at the structural break. The keeper runs on the
recovered checkpoint, and the Memory writer (`Librarian_writer`) reading the
turn log continues cleanly from the recovery's `Reset` line (RFC
`librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line`).

## Live resume after a purge

`masc_keeper_down` marks the keeper operator-paused, so `…/boot` afterwards is
refused with "commit Resume_owner through the directive endpoint". The
directive is Admin-only, so the request sends the local operator's session
(`MASC`, `BASE` and `admin_curl` as in
[Signing in](guides/sign-in.md#scripts-and-curl)):

```sh
KEEPER=verifier
OPERATOR_OPERATION_ID='<stable-unique-op-id>'
jq -cn \
  --arg operator_operation_id "$OPERATOR_OPERATION_ID" \
  '{action:"resume",operator_operation_id:$operator_operation_id}' |
admin_curl -X POST \
  -H 'Content-Type: application/json' \
  --data-binary @- \
  "$MASC/api/v1/keepers/$KEEPER/directive"
```

A `committed` response with `projection=committed_followup_failed` still lifts
the pause; the follow-up failure is a separate projection concern and was
observed to leave the lane cycling normally.

Known open item: user-block base64 images are outside both rules (garnet carries
2.46MB of PNG payload, 77% of its checkpoint — #25542); an image rule needs
a decision before it is added.

## Relation to the sanctioned pipeline

Purge is an explicit operator action, not an automatic runtime mechanism.
Settlement ceilings remain the normal capacity boundary (#25536, #25541,
#25544). If a purge is needed twice on
the same keeper, that is a signal the inflow paths (#25462 wake markers,
oversized tool results) are not closed — fix the inflow, do not schedule the
purge.
