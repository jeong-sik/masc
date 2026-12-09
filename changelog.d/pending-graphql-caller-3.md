### Changed

- `Graphql_api.handle_query` and `handle_request` take a required `~caller`. A GraphQL context without a caller used to pass every field permission and Patchbay check as the operator; it can no longer be built. `/graphql` refuses a request that reaches it without a bound caller with the auth gate's 401 instead of running it (#PR).
