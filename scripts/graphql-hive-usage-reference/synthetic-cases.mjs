// Hand-made documents for synthetic-schema.graphql. Each case lists the
// request variables it runs with: an object is the request's variables, null
// is a request with no variables at all. A null value and a missing key both
// leave a variable unset; any other JSON value, even false, 0 or "", sets it.

const NO_VARIABLES = [null];

export const syntheticCases = [
  {
    name: 'shorthand_and_output_enum',
    document: '{ ping status }',
    variables: NO_VARIABLES,
  },
  {
    name: 'aliases_and_selection_order',
    document: `query Q {
      b: user(id: "2") { name }
      a: user(id: "1") { mood id }
      ping
    }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'duplicate_fields_and_typename',
    document: '{ user(id: "1") { name name: name n2: name __typename } }',
    variables: NO_VARIABLES,
  },
  {
    name: 'fragments_before_operations',
    document: `query Q {
      user(id: 1) { ...UserBits ... on Named { name } }
    }
    fragment UserBits on User { friends(first: 3, order: DESC) { id } id }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'union_inline_fragments',
    document: `{
      search(text: "x") {
        __typename
        ... on User { name }
        ... on Post { title tags }
        ... on Bot { model mood }
      }
    }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'inline_fragments_without_type',
    document: '{ user(id: "1") { ... @include(if: true) { name } ... { id } } }',
    variables: NO_VARIABLES,
  },
  {
    name: 'node_with_interface_fragment',
    document: `query N($id: ID!) {
      node(id: $id) { id ... on User { status } ... on Named { mood } }
    }`,
    variables: [{ id: 'u1' }, { id: null }, {}, null],
  },
  {
    name: 'input_object_variables',
    document: `query P($order: Order, $filter: PostFilter) {
      posts(filter: $filter, order: $order) { id }
    }`,
    variables: [
      { order: 'ASC', filter: { status: 'ACTIVE' } },
      { order: 'ASC' },
      { filter: false },
      { order: null, filter: null },
      null,
    ],
  },
  {
    name: 'input_object_literal',
    document: `{
      posts(filter: { status: ACTIVE, tags: ["a", "b"], range: { from: 1 }, nested: { status: null } }) { id }
    }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'nested_input_object_literal',
    document: '{ posts(filter: { nested: { nested: { tags: ["x"], meta: { k: 1 } } } }) { id } }',
    variables: NO_VARIABLES,
  },
  {
    name: 'list_literals',
    document: `{
      nodes(ids: ["1", "2"]) { id }
      matrix(rows: [[1, 2], [3]])
      search(text: "t", kinds: ["a"]) { __typename }
    }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'enum_literals_in_lists_and_objects',
    document: '{ posts(order: DESC, filter: { colors: [RED] }) { color } }',
    variables: NO_VARIABLES,
  },
  {
    name: 'list_of_variables',
    document: `query L($b: ID!, $a: ID!) {
      nodes(ids: [$a, $b]) { id }
    }`,
    variables: [{ a: '1', b: '2' }, { a: '1' }, { a: null, b: null }, null],
  },
  {
    name: 'variables_inside_an_object',
    document: `query V($s: Status, $t: [String!]) {
      posts(filter: { status: $s, tags: $t }) { id }
    }`,
    variables: [{ s: 'ACTIVE', t: [] }, { t: ['x'] }, { s: 0, t: null }, null],
  },
  {
    name: 'null_arguments',
    document: `{
      posts(filter: null, order: null) { id }
      user(id: "1") { friends(first: null, order: ASC) { id } }
    }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'single_object_for_a_list_argument',
    document: '{ many(filters: { status: ACTIVE }) { id } }',
    variables: NO_VARIABLES,
  },
  {
    name: 'directives_and_their_order',
    document: `query D($skip: Boolean!, $inc: Boolean = true) @trace(level: 2, label: "op") @tag(name: "t") {
      ping @trace(label: "f", level: 1) @skip(if: $skip) @include(if: $inc)
      user(id: "1") @include(if: true) {
        ... on User @tag(name: "x") @skip(if: false) { name }
        ...F @skip(if: false) @include(if: $inc)
      }
    }
    fragment F on User @trace(level: 3) @tag(name: "frag") { id }`,
    variables: [{ skip: false, inc: true }, { skip: false }, null],
  },
  {
    name: 'mutation_with_input_variable',
    document: `mutation M($input: NewPost!) {
      createPost(input: $input) { id }
      setStatus(id: "1", status: PAUSED) { id }
    }`,
    variables: [{ input: { title: 't', tags: [] } }, { input: null }, null],
  },
  {
    name: 'mutation_with_input_literal',
    document: `mutation {
      createPost(input: { title: "t", tags: [], color: GREEN, filter: { range: { from: 1, to: 2 } } }) { id author { name } }
    }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'custom_scalar_literals',
    document: '{ echo(json: { a: 1, b: [1, { c: 2 }] }, strictJson: "x", at: "2020-01-01") }',
    variables: NO_VARIABLES,
  },
  {
    name: 'empty_list_and_object',
    document: '{ posts(filter: { tags: [] }) { id } echo(json: {}, strictJson: []) }',
    variables: NO_VARIABLES,
  },
  {
    // graphql_parser 0.14 raises on \u escapes, and masc rejects such a
    // request before it could count, so the escapes here are the ones it
    // reads.
    name: 'strings_and_numbers_are_hidden',
    document: `{
      search(text: """block
string""", limit: -3) { __typename }
      echo(json: 1.5e3, strictJson: "x\\n\\t\\"q\\" é")
      matrix(rows: [[-1]])
    }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'variable_default_values',
    document: `query Def($n: Int = 5, $o: Order = DESC, $f: PostFilter = { status: ACTIVE, range: { from: 1 } }) {
      posts(filter: $f, order: $o, first: $n) { id }
    }`,
    variables: [{ n: 1 }, null],
  },
  {
    name: 'two_named_operations',
    document: `query B { status }
    query A { ping user(id: "1") { name } }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'anonymous_operation_with_variables',
    document: `query ($id: ID!, $first: Int) {
      user(id: $id) { friends(first: $first, after: "c") { name } }
    }`,
    variables: [{ id: '1', first: 2 }, { id: '1' }, null],
  },
  {
    name: 'introspection',
    document: `{
      __typename
      __schema { queryType { name } types { kind } }
      __type(name: "User") { name enumValues { name } }
    }`,
    variables: NO_VARIABLES,
  },
  {
    name: 'object_literal_for_a_non_null_custom_scalar',
    document: '{ echo(strictJson: { a: 1 }) }',
    variables: NO_VARIABLES,
    referenceThrows: true,
  },
];
