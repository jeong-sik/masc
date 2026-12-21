// Writes the expected values for test/test_graphql_hive_usage.ml from Hive's
// own usage code (RFC the-registry-knows-who-reads-each-field §3.4, stage 3a).
// The OCaml test only reads the files this writes; it never runs Node.
//
//   npm ci --ignore-scripts      (in this directory)
//   node generate.mjs <masc checkout>
//
// The reference is @graphql-hive/core 0.24.0 with graphql 16.15.0, pinned in
// package.json and package-lock.json. The calls copy what the reference's
// usage collector does for every operation it reports
// (esm/client/usage.js:388-406, createCollector): collectSchemaCoordinates
// with processVariables false and the request's raw variables
// (esm/client/collect-schema-coordinates.js:3-239), and normalizeOperation
// with hideLiterals and removeAliases (esm/normalize/operation.js:8-70).
//
// Inputs:
//   - synthetic-schema.graphql and synthetic-cases.mjs here
//   - schema.graphql and every operation in dashboard/src/__generated__, its
//     text read from persisted-documents.json there
// Outputs, in <masc checkout>/test/fixtures/graphql_hive_usage/:
//   - synthetic.json, dashboard.json
// Each holds the schema as an introspection response, so the test does not
// depend on today's schema.graphql or Relay documents.

import { readFileSync, readdirSync, writeFileSync, mkdirSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import {
  Kind,
  TypeInfo,
  buildSchema,
  introspectionFromSchema,
  parse,
  validate,
  version as graphqlVersion,
} from 'graphql';
import { collectSchemaCoordinates, normalizeOperation } from '@graphql-hive/core';
import { syntheticCases } from './synthetic-cases.mjs';

const require = createRequire(import.meta.url);
const hiveCoreVersion = require('@graphql-hive/core/package.json').version;

const RELAY_DIR = 'dashboard/src/__generated__';
const OUT_DIR = 'test/fixtures/graphql_hive_usage';

// Relay writes each request's id, the SHA-256 of its text, into an
// `"id": "..."` property, once per operation artifact, and the text under that
// id into one file (persistConfig in dashboard/package.json, RFC §3.5).
const RELAY_ID = /"id": ("[0-9a-f]{64}")/g;
const RELAY_DOCUMENTS = 'persisted-documents.json';
const RELAY_OPERATION = /"operationKind": "(query|mutation|subscription)"/;

// Values for a variable that is set. Falsy JSON values first: the reference
// counts any value except null and undefined as set.
const SET_VALUES = [false, 0, '', [], {}, 'value'];

function fail(message) {
  throw new Error(message);
}

function introspection(schema) {
  const result = introspectionFromSchema(schema, {
    descriptions: false,
    specifiedByUrl: false,
    directiveIsRepeatable: false,
    schemaDescription: false,
    inputValueDeprecation: true,
    oneOf: false,
  });
  // Graphql_schema_meta reads kinds, names, fields, arguments, input fields,
  // enum values, interfaces, possible types and root types, and reads a
  // missing key as it reads null.
  const { directives: _directives, ...schemaRest } = result.__schema;
  return {
    data: { __schema: JSON.parse(JSON.stringify(schemaRest, keepWhatMetaReads)) },
  };
}

function keepWhatMetaReads(key, value) {
  return value === null || key === 'isDeprecated' || key === 'deprecationReason'
    ? undefined
    : value;
}

function declaredVariables(document) {
  return document.definitions.flatMap(definition =>
    definition.kind === Kind.OPERATION_DEFINITION
      ? (definition.variableDefinitions ?? []).map(v => v.variable.name.value)
      : [],
  );
}

function variants(names) {
  if (names.length === 0) {
    return [null];
  }
  const set = Object.fromEntries(names.map((name, i) => [name, SET_VALUES[i % SET_VALUES.length]]));
  const cleared = Object.fromEntries(names.map(name => [name, null]));
  const runs = [set, cleared, null];
  if (names.length > 1) {
    runs.push({ [names[0]]: SET_VALUES[0] });
  }
  return runs;
}

function run(schema, document, variables) {
  try {
    const entries = collectSchemaCoordinates({
      documentNode: document,
      processVariables: false,
      schema,
      typeInfo: new TypeInfo(schema),
      variables,
    });
    return { variables, coordinates: Array.from(entries).sort() };
  } catch (error) {
    return { variables, error: error.message };
  }
}

function expectCase(schema, { name, document: text, variables, referenceThrows = false }) {
  const document = parse(text);
  const problems = validate(schema, document);
  if (problems.length > 0) {
    fail(`${name}: graphql-js rejects the document: ${problems.map(p => p.message).join('; ')}`);
  }
  const runs = variables.map(v => run(schema, document, v));
  for (const r of runs) {
    if ((r.error !== undefined) !== referenceThrows) {
      fail(`${name}: reference error ${JSON.stringify(r.error)}, expected throw ${referenceThrows}`);
    }
  }
  return {
    name,
    document: text,
    normalized: normalizeOperation({ document, hideLiterals: true, removeAliases: true }),
    runs,
  };
}

function relayCases(repo) {
  const dir = join(repo, RELAY_DIR);
  const documents = JSON.parse(readFileSync(join(dir, RELAY_DOCUMENTS), 'utf8'));
  const cases = [];
  for (const file of readdirSync(dir).sort()) {
    if (!file.endsWith('.graphql.ts')) {
      continue;
    }
    const source = readFileSync(join(dir, file), 'utf8');
    if (!RELAY_OPERATION.test(source)) {
      continue;
    }
    const ids = [...source.matchAll(RELAY_ID)];
    if (ids.length !== 1) {
      fail(`${file}: expected one Relay request id, found ${ids.length}`);
    }
    const text = documents[JSON.parse(ids[0][1])];
    if (typeof text !== 'string') {
      fail(`${file}: ${RELAY_DOCUMENTS} has no text for its id`);
    }
    cases.push({
      name: file.replace(/\.graphql\.ts$/, ''),
      document: text,
      variables: variants(declaredVariables(parse(text))),
    });
  }
  return cases;
}

function writeFixture(path, schema, cases) {
  const reference = {
    package: '@graphql-hive/core',
    version: hiveCoreVersion,
    graphql: graphqlVersion,
  };
  const documents = cases.map(c => expectCase(schema, c));
  // One document per block keeps a regenerated diff readable; the schema
  // snapshot stays on one line.
  const body = [
    '{',
    `"reference": ${JSON.stringify(reference)},`,
    `"schema": ${JSON.stringify(introspection(schema))},`,
    '"documents": [',
    documents.map(d => JSON.stringify(d, null, 2)).join(',\n'),
    ']',
    '}',
    '',
  ].join('\n');
  writeFileSync(path, body);
  return documents;
}

function main() {
  const repo = process.argv[2] ?? fail('usage: node generate.mjs <masc checkout>');
  const out = join(repo, OUT_DIR);
  mkdirSync(out, { recursive: true });

  const synthetic = buildSchema(readFileSync(new URL('./synthetic-schema.graphql', import.meta.url), 'utf8'));
  const syntheticDocs = writeFixture(join(out, 'synthetic.json'), synthetic, syntheticCases);

  const masc = buildSchema(readFileSync(join(repo, 'schema.graphql'), 'utf8'));
  const relay = relayCases(repo);
  const dashboardDocs = writeFixture(join(out, 'dashboard.json'), masc, relay);

  const runs = docs => docs.reduce((n, d) => n + d.runs.length, 0);
  console.log(
    `@graphql-hive/core ${hiveCoreVersion}, graphql ${graphqlVersion}: ` +
      `synthetic ${syntheticDocs.length} documents / ${runs(syntheticDocs)} runs, ` +
      `dashboard ${dashboardDocs.length} documents / ${runs(dashboardDocs)} runs`,
  );
}

main();
