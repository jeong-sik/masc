let environment =
  match Radio_source_generated.stamp with
  | Some stamp -> [| "MASC_RADIO_SOURCE=" ^ stamp |]
  | None -> [||]
