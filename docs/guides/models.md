# Accounts, orders and models

MASC calls models through accounts that you connect: a Claude Code or Codex
login, an API key, a model server of your own. This guide says how a Keeper gets
an answer from them and how to change it. Every key of the settings file is in
[RUNTIME-TOML-REFERENCE.md](../RUNTIME-TOML-REFERENCE.md).

## Three words

- An **account** is one login, one key or one server. It belongs to a
  **service**, such as `claude-code`, `codex` or `openrouter`. A service can have
  several accounts.
- A **model** goes by the id its service calls it by, such as `claude-opus-5-6`.
- An **order** is a list of steps, and a step names a service and a model. A
  Keeper is given an order. It is not given a model or an account.

A turn calls step 1 on the accounts of its service, one after another. When none
of them answers, it calls step 2, and so on. A model is written once in an order,
however many accounts call it.

## Connect, put in order, look

1. **Connect an account.** `masc setup` lists the logins, API keys and local
   model servers this computer already has and connects the ones you mark. Later,
   use **Connect a model account** on the Models screen.
2. **Put models in order.** A new workspace has no order. The first account you connect
   makes one named `main`, which every Keeper uses, and the accounts after it join its
   end. Change its steps on the Models screen, or make another order and move Keepers
   to it.
3. **Look at who answers.** The same screen marks the step and the account each
   Keeper's next turn is answered by, and says why it passes over the ones before.

The Models screen is `#/models` in the dashboard and `Ctrl+L` in the terminal UI.
Only an administrator of the workspace can change it. A change is saved to the
settings file at once and holds from the next turn, without a restart. **Undo**, or
the key `u`, takes it back until the next save.

## In the settings file

The same thing in `<base-path>/.masc/config/runtime.toml`: two Claude Code
accounts, one Codex account and one API key, called in one order.

```toml
[providers.claude-code]
protocol = "claude-code"
command = "claude"
max-concurrent = 2

[providers.claude-second]
display-name = "Claude, second login"
protocol = "claude-code"
command = "claude"
account-home = "/srv/masc/claude-second"
max-concurrent = 2

[providers.codex]
protocol = "codex-app-server"
command = "codex"
max-concurrent = 2

[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "https://openrouter.ai/api/v1"
exact-body-timeout-s = 1200.0

[providers.openrouter.credentials]
type = "env"
key = "OPENROUTER_API_KEY"

[runtime]
default = "main"
max-context = 400000

[runtime.services.claude-code]
accounts = ["claude-code", "claude-second"]

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
  { service = "codex", model = "gpt-6.2-sol", effort = "medium" },
  { service = "openrouter", model = "deepseek/deepseek-v4-flash", effort = "high" },
]

[runtime.orders.quick]
steps = [
  { service = "codex", model = "gpt-6.2-sol", effort = "low" },
]

[runtime.assignments]
scout = "quick"
```

- `[providers.<account>]` is an account. Its service follows from it. For an
  official client it is the client. For an API it is the name of the account, or
  the one in `catalog-provider`: a second OpenRouter key goes in an account of
  another name with `catalog-provider = "openrouter"`.
- `[runtime.services.<service>]` puts the accounts of a service in order.
- `[runtime.orders.<order>]` is an order.
- `effort` says how hard the model reasons at that step. Without it the service does
  what it does on its own. Each model takes levels of its own. Some models of an API
  service take none, such as those of the GLM Coding Plan: the screen offers none, and
  a save that states one is refused.
- `default` is the order of every Keeper that `[runtime.assignments]` does not
  name. Here `scout` goes by `quick` and all others by `main`.

## Who is called, and when the next one is

A new turn of a Keeper on `main` can make four calls, in this sequence:
`claude-code`, `claude-second`, `codex`, `openrouter`. It stops at the first that
answers. It goes on to the next one when a call is refused or fails:

- the limit of the account is used up, or it is called too often;
- the login, the key or the payment is refused;
- the service has an error, has no room, does not answer in time, or cannot be
  reached;
- the model is not there, the request does not fit it, or the answer is empty.

An account that did not answer is remembered, for all Keepers:

| What happened | When it is called again |
| --- | --- |
| Its limit is used up, and the service said until when | At that time, or as soon as the account is seen to work again |
| It refused for its limit or the payment and gave no time | Last, until a time MASC sets: at most `rate_limit_backoff_cap_sec` of `[heartbeat]`, 900 seconds as shipped. When nothing else is left it is called at once |
| A server error, no room, a lost connection or no answer in time | After the accounts that did answer, until it answers. The Keeper that saw it fail tries it in its place on the next turn |
| The login or the key is refused, or the key file cannot be read | In its place on every turn, and the next one answers. It needs you: sign in again or replace the key |
| The account does not say where its key is, and the service needs one | No call goes out on it, and the next one answers. It needs you: say where the key is, in its `credentials` |

When every account waits for a time its service gave, the Keeper waits for the
earliest of them. A change to its order ends the wait.

A service can open a limit before the time it gave. MASC sees that in two ways:

- **The usage of the account has room again.** MASC reads the waiting Codex,
  Antigravity and Muse Code accounts one after another, and starts again
  `resting_usage_read_interval_sec` of `[heartbeat]` after the last one, 900
  seconds as shipped. An account with `usage-read` is read every `refresh-s`. No
  model is called for it. The read has to be sent after the refusal, and has to
  leave no limit in the way of a call; Codex also has to say that the account may
  be used. Room does not end a wait for a payment.
- **A call sent after the refusal is answered.** Claude Code gives its usage only
  during a turn, so nothing reads it while the account waits. Test the account on
  the Models screen, or with `masc models check`: an answer ends the wait.

One thing ends a turn before its last step: **the model has used a tool.** The turn
is not run again on another account, because the tool could run twice. The Keeper's
next turn goes on from what was saved, and starts with the accounts this one did not
reach.

### A spare

`spare` in `[runtime]` names one more order. When a Keeper of the operator has
called every step of its own order, its turn goes on with the steps of the spare
that its own order does not have. A step that takes less text than the narrowest
step of its own order is left out.

An order can stay off the spare one. Use this when the turns of its Keepers may run
only on the accounts of that order:

```toml
[runtime.orders.household]
spare = false
steps = [
  { service = "claude-code", model = "claude-sonnet-5-6", accounts = ["claude-second"] },
]
```

When none of its accounts answers, its Keepers wait or the turn fails. On the Models
screen this is **Stay off the spare order** in the menu of the order.

This holds for the turns of the Keepers and for nothing else. Some work on what a
Keeper reads and writes does not go by its order, also when every account of the
order answers:

- `librarian_exact` and `librarian_memory` read the conversation of a Keeper, and
  `hitl_auto_judge` reads what it gives to a tool. A job without `steps` follows the
  default order.
- An image that the model of the Keeper cannot read goes to another model that can,
  on any account of the server.

To keep these on the same accounts, give the jobs `steps` and name `vision_reader`
([MASC's own jobs, and images](#mascs-own-jobs-and-images)). Both settings are for
all Keepers of the server.

### People with an account of their own

On a server that people sign in to, a person can connect their own account. They
pick a model and an effort for it, and their Keepers call that and nothing else:
no order and no spare. See [account-server-setup.md](account-server-setup.md).

## The accounts of a service

```toml
[runtime.services.claude-code]
accounts = ["claude-code", "claude-second"]
start = "by_keeper"
```

- One account of a service is on: no table is needed.
- Two or more are on: `accounts` says which is called first. Without it, a step
  of that service is refused until you say.
- An account that is not in the list is called only by a step that names it:
  `{ service = "claude-code", model = "claude-opus-5-6", accounts = ["claude-second"] }`.
  Use this to keep an account for one order.
  On the Models screen this is **Exclude from Claude Code account order** in the menu
  of the account, with the name of its own service.
- `accounts = []` keeps all of them for the steps that name them.
- `start = "first"`, which is what holds without the key, begins with the first
  account every time, so the second one is used when the first rests.
  `start = "by_keeper"` lets each Keeper begin at one of them, always the same
  one, so the limits of all of them are used up side by side.
- `enabled = false` in the account is **Turn off** on the screen. The account keeps its
  settings and nothing calls it.

Two accounts that are signed in as the same person share one limit. The Models
screen says so.

### Taking an account out

An account that is off stays in the file for later. **Disconnect** on the Models
screen takes it out: its table, its place in `accounts` and the steps that only it
answers. The screen asks once and names those steps. An order keeps at least one step,
so put another model in it before you disconnect the last account it calls.

This cannot be undone. To use the account again, connect it again. Its login, or its key
in an environment variable, is still on this computer: **Connect a model account** offers it,
and removes a login you do not want. Any other key has to be pasted again. One written in
`runtime.toml` itself goes with the account.

## How much text a turn carries

Every model has a window: the most text it takes in one request, in tokens. The
catalog knows it. A conversation that fills a larger window costs more on every
call, so you can set a lower limit:

- `max-context` in `[runtime]` holds for all steps;
- `max-context` in an order takes its place for that order.

The limit only makes a window smaller. A turn is written once for the whole
order, so **the narrowest step sets how much of the conversation every step is
sent**. One model with a small window at the end of an order shortens what the
first one reads. Put it in an order of its own.

## MASC's own jobs, and images

MASC does some work outside a Keeper's turn. Each job has a table under
`[runtime.exact_output_lanes]`:

| Job | What it does |
| --- | --- |
| `librarian_exact` | notes what a Keeper is doing |
| `librarian_memory` | picks what a Keeper remembers. Runs only when its table states `max_output_tokens` |
| `workspace_memory_curator` | tidies the memory all Keepers share. Off in a new workspace |
| `workspace_memory_reader` | picks the shared memories that help with a Keeper's question. Runs only when its table states `enabled = true`: each question sends its models every shared memory that Keeper may read ([size and time](../spec/12-memory-systems.md#workspace-memory-ledger)) |
| `verifier_exact` | checks that finished work is done. Its model has to take tools |
| `hitl_auto_judge` | decides whether a tool may be used. Cannot be turned off |
| `board_attention_exact` | picks the Keeper that should see a new post. Cannot be turned off |
| `candle_appraiser` | sets the reward for finished work. Off in a new workspace |

A job without `steps` follows the default order, on the accounts that can do the
job. Give it steps to have it call something else:

```toml
[runtime.exact_output_lanes.board_attention_exact]
steps = [{ service = "openrouter", model = "deepseek/deepseek-v4-flash" }]

[runtime.exact_output_lanes.candle_appraiser]
enabled = false
```

A job calls an account only when the account states a limit: `max-concurrent` for
an official client, because each call starts a process, and
`exact-body-timeout-s` for an API, because a server that never ends its answer
would hold the job. Setup writes both.

A job an Add-on brings has its table under `[runtime.addon_exact_lanes]`, with
the same keys. It runs once the table is there.

When the model of a Keeper cannot read an image, another one reads it, and an
image is drawn by a model that can draw. MASC finds both by itself. To choose
them, name one step for each:

```toml
[runtime.media]
vision_reader = { service = "claude-code", model = "claude-opus-5-6" }
image_generator = { service = "codex", model = "gpt-6.2-sol" }
```

The reader you name is the only one that is called. When the one you name for
drawing does not answer, MASC goes on with the next one it finds.

A [Patchbay panel](patchbay-walkthrough.md) can use a different order for
each member and judge. A seat without an order uses the workspace default.
If you rename an order, update the seats that name it in their patches.
Turning a patch on checks the orders its connected seats will use.

## A model the catalog does not know

The catalog is built into MASC. It knows the window, the effort levels and the
price of the models of each service. For a model it does not have, such as one on
your own server, say it in the settings:

```toml
[providers.my-server]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:8000/v1"
exact-body-timeout-s = 1200.0

[runtime.services.my-server.models."org/model-27b"]
max-context = 131072
tools-support = true
thinking-support = false

[runtime.orders.local]
steps = [{ service = "my-server", model = "org/model-27b" }]
```

A server the catalog does not know is a service of its own, called by the name of
the account. It answers Keepers. MASC's own jobs need a service the catalog
knows. `max-context` and `tools-support` are always needed, and a Keeper needs a
model that takes tools.

`thinking-support` says whether the model reasons. When it does, also say how the
server is told to, or a step cannot set `effort` or `thinking`:

```toml
[runtime.services.my-server.models."org/model-27b"]
max-context = 131072
tools-support = true
thinking-support = true

[runtime.services.my-server.models."org/model-27b".capabilities]
thinking-control-format = "reasoning-effort"
accepted-reasoning-efforts = ["low", "medium", "high"]
```

`supports-image-input = true` under `capabilities` says that the model reads images.

You can say all of this on the Models screen. It asks for the window, the tools and
the images when you pick such a model, and fills in what the server says.
A Keeper order requires explicit tool support. A job can use a model without
tools unless the model also serves a Keeper. In the TUI, press Tab to answer
the tools question. When choosing an image reader, use the arrow keys to
confirm image support. Your answers are declarations in the settings and do
not run a provider test.

When you pick a new level and nobody lists the ones it takes, the screen shows which levels
it will allow in your settings. These are the levels you request and the ones
already in use by steps the server accepts for that model. A replacement that
keeps each step's effort carries those levels over. This is a local declaration.
It does not verify support at the provider. When the provider gives no
independent list, reopening the editor lets you add another level while
preserving your existing allowance. Catalog and account restrictions stay
in effect.

## From the command line

```bash
masc models found                     # this computer's logins, keys and servers, the
                                      # services, what Keepers call now, and what
                                      # each of MASC's own jobs still lacks
masc models connect < request.json    # connect accounts and change orders in one save
masc models listed --base-path . < account.json
                                      # the models the server of an account says it has
masc models check --base-path . < steps.json
                                      # ask each step one short question
```

They print JSON, take `--base-path` and `--port`, and go through the server of
the workspace when one runs. A request comes on standard input, because it can
hold a key.

`listed`, `check`, `check-default`, `masc runtime-verify`,
`masc runtime-token-sample` and `masc setup --connect` use the accounts of a workspace you select with
`--base-path` or recorded as the default. In any other workspace folder, add
`--base-path .`.

`connect` takes the `revision` that `found` printed. `with` is how to get in:
`{"own_login": true}` for the login you already have, `{"variable": "NAME"}` for a
key in the server's environment, `{"key": "..."}` for a pasted one. A server of your
own has no `service`: `with` is `{"address": "http://...", "key": null}` and `label`
is what to call it. `call` adds a step to the end of an order, and is only needed
when no order calls the service.

```json
{
  "expected_revision": "<revision>",
  "service": "openrouter",
  "with": { "variable": "OPENROUTER_API_KEY" },
  "call": { "order": "main", "model": "deepseek/deepseek-v4-flash", "effort": "high" }
}
```

To connect several in one save, send them as `accounts`, an array of the same without
the revision, beside `changes`: the changes to orders that go with them, or `[]`.

`listed` asks the server of a saved account for its models. An official client has
no such list. For a choice made from `found`, send its revision and a fresh
lowercase UUIDv7 for this read.

```json
{
  "account": "openrouter",
  "expected_revision": "<revision>",
  "listing_id": "019ae144-abc1-7012-9012-abcdef987651"
}
```

A changed file returns `revision_conflict` before the provider is contacted.
Read the settings again and let the person choose. On success check `ok`,
`listing_id`, `account` and `source_revision` against the choice before using
`models`. A revision identifies the settings read for this call. It cannot
guarantee the provider's offerings stay the same. Older callers can still
send only `account` to ask about the current file without a revision check.

`check` prints a line for each step as it answers. It asks the first account that
is on, or the one in `accounts`:

```json
{ "steps": [{ "service": "codex", "model": "gpt-6.2-sol", "effort": "medium" }] }
```

A question uses a little of the account's limit. This command does both for one
service without a screen. It connects the login or key this computer has and asks it:

```bash
masc setup --base-path <workspace> --connect <service>
```

## What a save refuses

A save that is refused changes nothing, and the answer says where the fault is:

- a step whose service has no account, or none that is on;
- a step of a service with two accounts on and nothing that says which is first;
- an `effort` the model does not take. The refusal lists the ones it takes;
- a model whose window nobody states;
- a window that is too small for the official client that runs the model;
- a value the service has no field for, such as `temperature` for Claude Code;
- a job on a model or an account that cannot do it;
- an order that something still uses, when you remove it. The default order, the
  spare and Keeper assignments are checked here.

Only what the change brings in is judged. A step that was already wrong does not
stop you from changing something else.

A newer MASC can bring a catalog that no longer agrees with a step you have. The
server then starts without that step, and logs which one and why. The Models
screen and `/health` say it too. When it was the only step of an order, the server
refuses the file ([below](#editing-the-file-yourself)).

## Why this model answered

- **The Models screen** says for each Keeper which account answers its next turn,
  what was passed over before it and why, and what answered last.
- **`Query.modelSettings`** in GraphQL is what the screen reads: `next`,
  `skipped` and `lastAnswered` of each entry of `keepers`.
- **The log** of the server names a step that no account answers, and each one it
  started without.

If the answer came from further down than you expect, read the state of the
accounts above it. The usual reasons are a limit that is used up until a stated
time, a login that ended, and an account that is off.

## Editing the file yourself

The Models screen and the commands leave the rest of the file as you wrote it. A
comment inside a part they rewrite can be lost, and the answer says so.

You can edit the same file by hand. A running server reads your edit when it
restarts, or when you choose **Reload**, which the Models screen offers when
the file has changed. A key that none of these tables has, and a table that nothing
reads, are errors and not warnings. A running server then goes on with the settings it
has, and says where the key or the table is.

A server that refuses the accounts or the orders of its file comes up without Keepers.
Its log and the dashboard say why. Correct the settings and save them, and the server
starts the Keepers at once. The dashboard has the whole file under
**Settings → Settings file**. When you corrected it in an editor of your own, choose
**Reload the settings file after editing**, which stands beside the reason on the
Models screen. The button is called **Load now** when the screen has seen the
corrected file already, and it is `r` in the terminal. You can also run
`masc setup` once or restart the server. Any save does it too, on the Models screen or
with `masc models connect`.

A file that MASC cannot open, that is no TOML, or that has a wrong value in another
setting keeps the server from starting, and the last lines it prints say why. A server
that finds no file writes the one MASC ships with and starts on that.
