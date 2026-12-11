type self_authenticated_reason =
  | Mcp_transport
  | Signed_addon_webhook
  | External_oauth_callback
  | Websocket_upgrade
  | Browser_session
  | Person_mcp
  | Multi_account_dashboard
  | Subpath_dispatch

type reader =
  | Signed_in
  | Anyone

type t =
  | Always_public
  | Ready_read of reader
  | Read_auth
  | Permission of Masc_domain.permission
  | Token_permission of Masc_domain.permission
  | Private_token_permission of Masc_domain.permission
  | Tool of { tool_name : string }
  | Tool_observation of { tool_name : string }
  | Tool_actor of { tool_name : string }
  | Manage_own_provider
  | Manage_own_keeper
  | Self_authenticated of self_authenticated_reason
