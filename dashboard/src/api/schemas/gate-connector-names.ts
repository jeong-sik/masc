// Gate connector names schema — schema-at-boundary for
// `GET /api/v1/gate/connector/names?name=<connector>&scope=<scope>`
// (handle_gate_connector_names in lib/server/server_routes_http_routes_channel_gate.ml).
//
// The route is read-authenticated: what a connector learned about its people
// and places stays out of the public connector status. `mappings` is one page
// of id → name pairs. Follow `next_after_id` when `has_more` is true.
// Fields the route adds later are dropped on decode.

import { Schema } from '../../lib/wire-schema'

const NameMappingSchema = Schema.Struct({
  id: Schema.NonEmptyString,
  name: Schema.NonEmptyString,
})

const ConnectorNamesSchema = Schema.Struct({
  connector_id: Schema.NonEmptyString,
  kind: Schema.Literal('channel', 'person', 'server'),
  after_id: Schema.Union(Schema.NonEmptyString, Schema.Null),
  next_after_id: Schema.Union(Schema.NonEmptyString, Schema.Null),
  has_more: Schema.Boolean,
  mappings: Schema.Array(NameMappingSchema),
})

export type GateConnectorNameMapping = Schema.Schema.Type<typeof NameMappingSchema>
export type GateConnectorNames = Schema.Schema.Type<typeof ConnectorNamesSchema>

/** Throws a `ParseError` that names the field that drifted. */
export const parseGateConnectorNamesResponse = Schema.decodeUnknownSync(ConnectorNamesSchema)
