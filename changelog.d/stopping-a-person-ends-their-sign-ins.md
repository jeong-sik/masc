### Upgrade notes

- Once the log of the accounts holds an access token with a name, or a sign-in or token that an Admin ended for somebody else, an earlier build cannot read the log and does not start. To be able to go back, stop the server and copy `<base-path>/.masc` and `~/.config/masc/authz-stores/` before the first start of this build.
- Enabling a person whom you disabled no longer gives them back their sign-ins and access tokens. A program that holds one of the tokens needs a new one.

### Changed

- Disabling or deleting a person, and taking the Admin role away for a security incident, end every sign-in and access token of that person. Enabling the person used to bring them back, a stolen cookie too.
