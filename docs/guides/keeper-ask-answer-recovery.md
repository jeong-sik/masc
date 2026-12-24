# A question's answer, and what follows it

A question (`masc_ask`) does not stop the Keeper that asked it. The question log
(`Keeper_ask_store`) owns the answer. The Keeper's event queue carries a pointer
to it: the question's id and the conversation the answer returns to.

## Recording

`POST /api/v1/keepers/ask-answer` commits the pointer and then appends the
answer, inside the Keeper's queue owner lock. A recorded answer therefore always
has its pointer, and no job delivers answers later.

| HTTP | Body | What it means |
| --- | --- | --- |
| 200 | `recorded: true` | This answer is recorded and queued |
| 409 | `state: "answered"`, `recorded: true` | Another answer came first; it stands |
| 409 | `state: "withdrawn"`, `recorded: false` | The Keeper took the question back |
| 500 | `state: "recording_unconfirmed"`, `recorded: true` | The append happened and could not be read back; read the question again |
| 503 | `state: "keeper_shutting_down"`, `recorded: false` | A shutdown holds the Keeper's intake; the question stays open |
| other | `error` | Refused; `error` says why |

An answer waits in the queue while its Keeper is off. If the question log cannot
be read when the pointer is taken, that queue entry stays pending and the other
entries go on.

## What the Keeper reads

The turn's input holds the whole question, the choices as offered, and each
answer, under the question's own Task, Goal and asking turn. A value the question
did not record stays `null`; the Keeper's present Task is not used in its place.

## What followed

`KeeperAskAnswered` in `Query.keeperAsks`, and in `node(id:)` of a question,
says what came after the answer (`Keeper_ask_followup`):

- `turn`: the latest recorded point of the turn that took the answer. A failed
  turn's answer is delivered again, so `STARTED` can follow an earlier end.
  `TAKEN_WITHOUT_TURN` is an entry that left the queue with no turn recorded.
- `toolResults`: the calls made in turns whose input held this answer, counted
  by how each ended. `unconfirmed` holds deferred, unsettled and damaged ones.
  The count shows that the answer was in the input, not that it caused the call.

Either is `null` when its record cannot be read, and the server log says why.
The dashboard shows both under an answered question in the connector timeline.
