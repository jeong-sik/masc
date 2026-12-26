### Fixed

- GitHub can be connected from the dashboard with an OAuth app of your own, after `credential_source = "oauth_exchange"` in `identity-overrides/github.toml`. Its row has 「앱 설정」, and Connect opens GitHub's sign-in page. Detach GitHub first on a Keeper that is attached through `gh`. Before, the form was hidden, and Connect ran a `gh` login and ended in an error.
- Connect signs `gh` in at the host that the declaration names in `credential_source_host`. It used to sign in to `github.com` whatever the file said, and only for the service with the id `github`.
- GitHub declared with a token on file is connected at once. Connect used to run a `gh` login first, which replaced the Keeper's own.

### Changed

- The dashboard has no 「앱 설정」 for a service that signs in without an app, such as Figma Desktop. `POST /api/v1/keepers/oauth/client` answers 400 and names the service. It used to save an app that nothing read. For GitHub as shipped, which uses the Keeper's `gh` login, it answers the same.
