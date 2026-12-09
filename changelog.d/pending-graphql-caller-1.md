### Exempt

- Test only: `Masc_test_deps.operator_caller ()` builds the operator caller (an unnarrowed Admin browser session), and the GraphQL suites that left the caller out pass it explicitly, so a later change can make the caller required; no product behavior change (#PR).
