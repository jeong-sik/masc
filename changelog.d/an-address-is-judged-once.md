### Upgrade notes

- Look at the `[voice]` section of `runtime.toml`, or at `voice_config.json`, before you update. A `base_url` or `mcp_url` there has to start with `http://` or `https://`: write `http://127.0.0.1:2022/v1` where it says `127.0.0.1:2022/v1`. An empty address, one with a user name, and one whose host name starts with an IPv4 address (as the names of `nip.io` and `sslip.io` do) are refused too. Write the IP address itself for the last. A voice server that reads a user name and a password from the address can no longer be used. Delete every `health_url` line, which nothing ever used. One refused line refuses the whole section. The server still starts, but speaking and transcribing fail, with the name of the field, until the line is mended. `masc voice-verify` shows the same message.
- A service that publishes its authorization or token address over plain `http` can no longer be signed in to, and a login that is there is not renewed. The message names the address. The login is kept, and is renewed again once the service publishes `https`, unless it has expired there by then. When only its registration address is plain, create an app at the service and save it in the app settings of that service.
- An identity file is refused while its `mcp_url` or its setup link holds a user name or a host name that starts with an IPv4 address. The same holds for `graphql_url` under `[repositories]`. MASC never sent the user name, so delete it. Only that service, or what MASC asks GitHub with this setting, stops, and MASC says why.
- An Add-on installation is not loaded while the `destination` of an outbound webhook has a host name that starts with an IPv4 address, holds an escaped character or a letter outside ASCII, or has a port outside 1 to 65535. Write a name with other letters in its `xn--` form.

### Fixed

- The sign-in code, the client secret and the refresh token of a login go only to `https` addresses. MASC used the addresses that a service publishes for them without asking for `https`.
- A voice endpoint written without `http://` or `https://` is refused. It loaded, and its key went out unencrypted.
- A model request goes only to the server that its address names. With a host name that starts with an IPv4 address it went to that IP address on the default port, with the key of the provider. It is refused now, and the message says what a host name is made of.
- One MCP session that followed a resource address MASC cannot read turned the finished tool calls of every session into internal errors. The calls are answered now.
- Whoever reviews an answer to a guest reads each link with the server that the link names. It could be shown with another one.
- A reply that holds a link MASC cannot read is stored. The finished reply was lost and the turn failed. A web page, a search, a Slack message and the link previews of a screen also keep the rest when one address in them cannot be read.
- A public address whose host name starts with an IPv4 address, such as `http://192.168.0.10.nip.io:8935`, works. Links were built on it, and every request to it was refused.
- The title and the preview of a link are of the server that the link names. They could be of another one.
- A click on a macOS notice opens the dashboard on a server without a public address. It opened nothing.
- `masc_web_fetch` says that the address is wrong when it holds a space or a line break, or a port above 65535. It said that the service was not available, although it had sent nothing there.
- A request to an address without a server is refused. It went to `localhost`.
- The settings export names every repository whose address holds an account, as a place where the file may hold a secret. It left some of them out. A repository address that cannot be read no longer stops the export.
- The server starts when `registry_url` or `usage_url` of `[graphql_hive]` holds an address that cannot be read. That part of Hive is off and the log names the setting, as for any other wrong address there.

### Changed

- MASC sends a request only when it reads the host and the port of the address as they are written. A name with a letter outside ASCII has to be in its `xn--` form.
- When the revocation address of a service is not `https`, disconnecting the login says that no request was sent, and why.
- `/api/v1/voice/setup` refuses an address that the voice settings could not be loaded with. It no longer takes or answers `health_url`.
- A refused `base_url` or `mcp_url` is named in the message without its value, since an address can hold a password. When an MCP server names an authorization server that MASC cannot use, the message says so and leaves the user name and password of that address out.
- Reading an MCP resource whose address cannot be read answers `-32602`. It was an internal error.
- Two answers that could not come up are gone: `public_base_url_not_http` of Play, and the `problem` of the OAuth `callback`. A wrong public address is refused when `runtime.toml` is loaded, as before.

### Internal

- `Url_text` is the one reader of an address that somebody else wrote. `Https_address`, `Voice_address` and `Public_base_url` each hold an address that was judged once, by the rule of its own use.
