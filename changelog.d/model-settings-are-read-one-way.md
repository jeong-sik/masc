### Upgrade notes

- A Kimi, Vibe, Muse or Grok account in `runtime.toml` that has `credentials` is
  no longer called. These clients run on their own login on the computer: Kimi
  and Vibe ignored the file until now, and every turn on such a Muse or Grok
  account failed. The server goes past such an account. When it is the only one
  an order can call, the server waits for model setup and no Keeper runs. Before
  you update, take `credentials` out of every `[providers.<name>]` with
  `protocol = "acp"` and a `driver` other than `antigravity`. masc itself never
  wrote one there.
- `masc-exec-ssh-bootstrap --corporation` is refused when neither `--tenant` nor
  the endpoint names a tenant. An earlier run of that kind made the folders of
  its Keepers under `corps/` in the endpoint's `remote_root`, where no server
  looks. With `--github-token-file` the GitHub login of the Keeper is there too.
  Delete them.
- An order cannot get a new name that begins or ends with a space. An order that
  has one in the file goes on working. A script that puts a Keeper on an order
  with `POST /api/v1/config/patch` has to send the name as the file has it: spaces
  around it are no longer taken off.
- For a file that a server starts on, `masc doctor --json` gives the check
  `runtime_configuration` as `satisfied` even when the server goes past a step in
  it. A script that looks for such steps reads the `message` of that check, or
  `steps_passed_over` in `/health`.
- `masc runtime-verify` checks a runtime although another step of the file cannot
  be used. When the server goes past the step of the runtime itself, the code is
  `runtime_not_configured` with the reason in `detail`. For a runtime whose key
  file cannot be read it is `invalid_credential`. Both were
  `invalid_configuration`.

### Fixed

- One account that cannot be called no longer keeps the server from starting. A
  setting its protocol does not take, or a row that a newer built-in catalog
  brings for it, ended an update with "Model setup required" and every Keeper
  stopped, and it refused every other change to the file. The server goes past
  the step, or past the one account when another account of the step answers. The
  log and `steps_passed_over` in `/health` say which. A change that adds such a
  call is refused at the step, with the account and the reason.
- An internal job, or the model chosen to read or make images, no longer keeps
  the server from starting when its account cannot be called. Only that job is
  off until the file is mended, or reading images for the models that cannot see
  them. To make images, masc picks another model that can.
- A model written by another of its names in the catalog no longer stops the
  whole file at start.
- A `vertex-gemini` account without `catalog-provider` takes the window and the
  list of models from the catalog's Gemini. The file was refused until somebody
  copied the window into it, and the list was empty.
- `masc`, `masc doctor`, the last check of `masc setup` and `masc runtime-verify`
  judge `runtime.toml` as the server does. They took one step that cannot be used
  for a broken file, so `masc` opened the setup journey beside running Keepers.
  They say now what the server goes past, and at which key.
- `masc-lane-cli-probe` and `masc-keeper-capability-probe` run on a file with a
  step that cannot be used, as the server does.
- The usage of Kimi and Vibe is no longer booked under a login file that they
  never read. masc took such an account for a login of its own, and called it
  after the login of the computer was used up.
- A Keeper on an order whose name begins or ends with a space answers, and its
  settings can be saved.
- When `runtime.toml` cannot be read, the settings of a Keeper in `masc-tui` and
  the form for a new Keeper in the dashboard say why no order can be chosen. The
  settings showed a Keeper without an order, and the form took a choice that the
  server then refused.
- `masc-exec-ssh-bootstrap --tenant` ends with the lines to add to
  `runtime.toml` when the endpoint declares no tenant. It reported success, and
  the server went on without the tenant.

### Internal

- One function says which catalog provider describes an account. The request, the
  admission of the orders, the list of models and the recommended temperature ask
  it.
- What a server goes past in `runtime.toml` is logged by the process that comes up
  on the file, and not by each one that reads it.
