type cache = Revalidate | No_store | Private_no_store

let stream cache =
  let cache_control = match cache with
    | Revalidate -> "no-cache"
    | No_store -> "no-store"
    | Private_no_store -> "private, no-store"
  in
  [ "content-type", Mcp_transport_protocol.Http_negotiation.sse_content_type
  ; "cache-control", cache_control
  ; "x-accel-buffering", "no"
  ; "connection", "close"
  ]
