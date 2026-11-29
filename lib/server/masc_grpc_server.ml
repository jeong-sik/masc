(** MASC gRPC Server.

    Runs the gRPC workspace service on a separate port (default 8936).
    Configurable via MASC_GRPC_PORT environment variable.

    The server runs in a forked Eio fiber alongside the HTTP/SSE server.
    It uses grpc-direct's Eio-native implementation for h2c (HTTP/2 cleartext). *)

(** SSOT: [Env_config.Transport.grpc_port]. *)
let default_port = Env_config.Transport.grpc_port

let health_service_name = "grpc.health.v1.Health"

(** Read the configured gRPC port from environment or use default. *)
let configured_port () = Env_config.Transport.grpc_port

(** Check whether gRPC is enabled (default: enabled, opt-out via env). *)
let is_enabled () = Env_config.Transport.grpc_enabled ()

module Reflection_bridge = struct
  let reflection_v1_service_name = "grpc.reflection.v1.ServerReflection"
  let reflection_v1alpha_service_name = "grpc.reflection.v1alpha.ServerReflection"

  type request =
    | ListServices
    | FileContainingSymbol of string
    | FileByFilename of string
    | Unknown

  module Wire = struct
    let req_file_by_filename = 3
    let req_file_containing_symbol = 4
    let req_list_services = 7
    let resp_original_request = 2
    let resp_file_descriptor_response = 4
    let resp_list_services_response = 6
    let resp_error_response = 7
    let list_service_service = 1
    let service_name = 1
    let error_code = 1
    let error_message = 2
    let file_descriptor_proto = 1
  end

  let grpc_health_descriptor_b64 =
    "ChtncnBjL2hlYWx0aC92MS9oZWFsdGgucHJvdG8SDmdycGMuaGVhbHRoLnYxIi4KEkhlYWx0aENoZWNrUmVxdWVzdBIYCgdzZXJ2aWNlGAEgASgJUgdzZXJ2aWNlIrEBChNIZWFsdGhDaGVja1Jlc3BvbnNlEkkKBnN0YXR1cxgBIAEoDjIxLmdycGMuaGVhbHRoLnYxLkhlYWx0aENoZWNrUmVzcG9uc2UuU2VydmluZ1N0YXR1c1IGc3RhdHVzIk8KDVNlcnZpbmdTdGF0dXMSCwoHVU5LTk9XThAAEgsKB1NFUlZJTkcQARIPCgtOT1RfU0VSVklORxACEhMKD1NFUlZJQ0VfVU5LTk9XThADMq4BCgZIZWFsdGgSUAoFQ2hlY2sSIi5ncnBjLmhlYWx0aC52MS5IZWFsdGhDaGVja1JlcXVlc3QaIy5ncnBjLmhlYWx0aC52MS5IZWFsdGhDaGVja1Jlc3BvbnNlElIKBVdhdGNoEiIuZ3JwYy5oZWFsdGgudjEuSGVhbHRoQ2hlY2tSZXF1ZXN0GiMuZ3JwYy5oZWFsdGgudjEuSGVhbHRoQ2hlY2tSZXNwb25zZTABYgZwcm90bzM="
  ;;

  let grpc_reflection_descriptor_b64 =
    "CiNncnBjL3JlZmxlY3Rpb24vdjEvcmVmbGVjdGlvbi5wcm90bxISZ3JwYy5yZWZsZWN0aW9uLnYxIvMCChdTZXJ2ZXJSZWZsZWN0aW9uUmVxdWVzdBISCgRob3N0GAEgASgJUgRob3N0EioKEGZpbGVfYnlfZmlsZW5hbWUYAyABKAlIAFIOZmlsZUJ5RmlsZW5hbWUSNgoWZmlsZV9jb250YWluaW5nX3N5bWJvbBgEIAEoCUgAUhRmaWxlQ29udGFpbmluZ1N5bWJvbBJiChlmaWxlX2NvbnRhaW5pbmdfZXh0ZW5zaW9uGAUgASgLMiQuZ3JwYy5yZWZsZWN0aW9uLnYxLkV4dGVuc2lvblJlcXVlc3RIAFIXZmlsZUNvbnRhaW5pbmdFeHRlbnNpb24SQgodYWxsX2V4dGVuc2lvbl9udW1iZXJzX29mX3R5cGUYBiABKAlIAFIZYWxsRXh0ZW5zaW9uTnVtYmVyc09mVHlwZRIlCg1saXN0X3NlcnZpY2VzGAcgASgJSABSDGxpc3RTZXJ2aWNlc0IRCg9tZXNzYWdlX3JlcXVlc3QiZgoQRXh0ZW5zaW9uUmVxdWVzdBInCg9jb250YWluaW5nX3R5cGUYASABKAlSDmNvbnRhaW5pbmdUeXBlEikKEGV4dGVuc2lvbl9udW1iZXIYAiABKAVSD2V4dGVuc2lvbk51bWJlciKuBAoYU2VydmVyUmVmbGVjdGlvblJlc3BvbnNlEh0KCnZhbGlkX2hvc3QYASABKAlSCXZhbGlkSG9zdBJWChBvcmlnaW5hbF9yZXF1ZXN0GAIgASgLMisuZ3JwYy5yZWZsZWN0aW9uLnYxLlNlcnZlclJlZmxlY3Rpb25SZXF1ZXN0Ug9vcmlnaW5hbFJlcXVlc3QSZgoYZmlsZV9kZXNjcmlwdG9yX3Jlc3BvbnNlGAQgASgLMiouZ3JwYy5yZWZsZWN0aW9uLnYxLkZpbGVEZXNjcmlwdG9yUmVzcG9uc2VIAFIWZmlsZURlc2NyaXB0b3JSZXNwb25zZRJyCh5hbGxfZXh0ZW5zaW9uX251bWJlcnNfcmVzcG9uc2UYBSABKAsyKy5ncnBjLnJlZmxlY3Rpb24udjEuRXh0ZW5zaW9uTnVtYmVyUmVzcG9uc2VIAFIbYWxsRXh0ZW5zaW9uTnVtYmVyc1Jlc3BvbnNlEl8KFmxpc3Rfc2VydmljZXNfcmVzcG9uc2UYBiABKAsyJy5ncnBjLnJlZmxlY3Rpb24udjEuTGlzdFNlcnZpY2VSZXNwb25zZUgAUhRsaXN0U2VydmljZXNSZXNwb25zZRJKCg5lcnJvcl9yZXNwb25zZRgHIAEoCzIhLmdycGMucmVmbGVjdGlvbi52MS5FcnJvclJlc3BvbnNlSABSDWVycm9yUmVzcG9uc2VCEgoQbWVzc2FnZV9yZXNwb25zZSJMChZGaWxlRGVzY3JpcHRvclJlc3BvbnNlEjIKFWZpbGVfZGVzY3JpcHRvcl9wcm90bxgBIAMoDFITZmlsZURlc2NyaXB0b3JQcm90byJqChdFeHRlbnNpb25OdW1iZXJSZXNwb25zZRIkCg5iYXNlX3R5cGVfbmFtZRgBIAEoCVIMYmFzZVR5cGVOYW1lEikKEGV4dGVuc2lvbl9udW1iZXIYAiADKAVSD2V4dGVuc2lvbk51bWJlciJUChNMaXN0U2VydmljZVJlc3BvbnNlEj0KB3NlcnZpY2UYASADKAsyIy5ncnBjLnJlZmxlY3Rpb24udjEuU2VydmljZVJlc3BvbnNlUgdzZXJ2aWNlIiUKD1NlcnZpY2VSZXNwb25zZRISCgRuYW1lGAEgASgJUgRuYW1lIlMKDUVycm9yUmVzcG9uc2USHQoKZXJyb3JfY29kZRgBIAEoBVIJZXJyb3JDb2RlEiMKDWVycm9yX21lc3NhZ2UYAiABKAlSDGVycm9yTWVzc2FnZTKJAQoQU2VydmVyUmVmbGVjdGlvbhJ1ChRTZXJ2ZXJSZWZsZWN0aW9uSW5mbxIrLmdycGMucmVmbGVjdGlvbi52MS5TZXJ2ZXJSZWZsZWN0aW9uUmVxdWVzdBosLmdycGMucmVmbGVjdGlvbi52MS5TZXJ2ZXJSZWZsZWN0aW9uUmVzcG9uc2UoATABYgZwcm90bzM="
  ;;

  let grpc_reflection_v1alpha_descriptor_b64 =
    "ChhyZWZsZWN0aW9uX3YxYWxwaGEucHJvdG8SF2dycGMucmVmbGVjdGlvbi52MWFscGhhIvgCChdTZXJ2ZXJSZWZsZWN0aW9uUmVxdWVzdBISCgRob3N0GAEgASgJUgRob3N0EioKEGZpbGVfYnlfZmlsZW5hbWUYAyABKAlIAFIOZmlsZUJ5RmlsZW5hbWUSNgoWZmlsZV9jb250YWluaW5nX3N5bWJvbBgEIAEoCUgAUhRmaWxlQ29udGFpbmluZ1N5bWJvbBJnChlmaWxlX2NvbnRhaW5pbmdfZXh0ZW5zaW9uGAUgASgLMikuZ3JwYy5yZWZsZWN0aW9uLnYxYWxwaGEuRXh0ZW5zaW9uUmVxdWVzdEgAUhdmaWxlQ29udGFpbmluZ0V4dGVuc2lvbhJCCh1hbGxfZXh0ZW5zaW9uX251bWJlcnNfb2ZfdHlwZRgGIAEoCUgAUhlhbGxFeHRlbnNpb25OdW1iZXJzT2ZUeXBlEiUKDWxpc3Rfc2VydmljZXMYByABKAlIAFIMbGlzdFNlcnZpY2VzQhEKD21lc3NhZ2VfcmVxdWVzdCJmChBFeHRlbnNpb25SZXF1ZXN0EicKD2NvbnRhaW5pbmdfdHlwZRgBIAEoCVIOY29udGFpbmluZ1R5cGUSKQoQZXh0ZW5zaW9uX251bWJlchgCIAEoBVIPZXh0ZW5zaW9uTnVtYmVyIscEChhTZXJ2ZXJSZWZsZWN0aW9uUmVzcG9uc2USHQoKdmFsaWRfaG9zdBgBIAEoCVIJdmFsaWRIb3N0ElsKEG9yaWdpbmFsX3JlcXVlc3QYAiABKAsyMC5ncnBjLnJlZmxlY3Rpb24udjFhbHBoYS5TZXJ2ZXJSZWZsZWN0aW9uUmVxdWVzdFIPb3JpZ2luYWxSZXF1ZXN0EmsKGGZpbGVfZGVzY3JpcHRvcl9yZXNwb25zZRgEIAEoCzIvLmdycGMucmVmbGVjdGlvbi52MWFscGhhLkZpbGVEZXNjcmlwdG9yUmVzcG9uc2VIAFIWZmlsZURlc2NyaXB0b3JSZXNwb25zZRJ3Ch5hbGxfZXh0ZW5zaW9uX251bWJlcnNfcmVzcG9uc2UYBSABKAsyMC5ncnBjLnJlZmxlY3Rpb24udjFhbHBoYS5FeHRlbnNpb25OdW1iZXJSZXNwb25zZUgAUhthbGxFeHRlbnNpb25OdW1iZXJzUmVzcG9uc2USZAoWbGlzdF9zZXJ2aWNlc19yZXNwb25zZRgGIAEoCzIsLmdycGMucmVmbGVjdGlvbi52MWFscGhhLkxpc3RTZXJ2aWNlUmVzcG9uc2VIAFIUbGlzdFNlcnZpY2VzUmVzcG9uc2USTwoOZXJyb3JfcmVzcG9uc2UYByABKAsyJi5ncnBjLnJlZmxlY3Rpb24udjFhbHBoYS5FcnJvclJlc3BvbnNlSABSDWVycm9yUmVzcG9uc2VCEgoQbWVzc2FnZV9yZXNwb25zZSJMChZGaWxlRGVzY3JpcHRvclJlc3BvbnNlEjIKFWZpbGVfZGVzY3JpcHRvcl9wcm90bxgBIAMoDFITZmlsZURlc2NyaXB0b3JQcm90byJqChdFeHRlbnNpb25OdW1iZXJSZXNwb25zZRIkCg5iYXNlX3R5cGVfbmFtZRgBIAEoCVIMYmFzZVR5cGVOYW1lEikKEGV4dGVuc2lvbl9udW1iZXIYAiADKAVSD2V4dGVuc2lvbk51bWJlciJZChNMaXN0U2VydmljZVJlc3BvbnNlEkIKB3NlcnZpY2UYASADKAsyKC5ncnBjLnJlZmxlY3Rpb24udjFhbHBoYS5TZXJ2aWNlUmVzcG9uc2VSB3NlcnZpY2UiJQoPU2VydmljZVJlc3BvbnNlEhIKBG5hbWUYASABKAlSBG5hbWUiUwoNRXJyb3JSZXNwb25zZRIdCgplcnJvcl9jb2RlGAEgASgFUgllcnJvckNvZGUSIwoNZXJyb3JfbWVzc2FnZRgCIAEoCVIMZXJyb3JNZXNzYWdlMpMBChBTZXJ2ZXJSZWZsZWN0aW9uEn8KFFNlcnZlclJlZmxlY3Rpb25JbmZvEjAuZ3JwYy5yZWZsZWN0aW9uLnYxYWxwaGEuU2VydmVyUmVmbGVjdGlvblJlcXVlc3QaMS5ncnBjLnJlZmxlY3Rpb24udjFhbHBoYS5TZXJ2ZXJSZWZsZWN0aW9uUmVzcG9uc2UoATABYgZwcm90bzM="
  ;;

  let grpc_masc_descriptor_b64 =
    String.concat ""
      [ "ChRtYXNjX3dvcmtzcGFjZS5wcm90bxIRbWFzYy53b3Jrc3BhY2UudjEimAEKDUhlYXJ0YmVhdFBpbmcSHQoKYWdlbnRfbmFtZRgB"
      ; "IAEoCVIJYWdlbnROYW1lEh0KCnNlc3Npb25faWQYAiABKAlSCXNlc3Npb25JZBIhCgx0aW1lc3RhbXBfbXMYAyABKANSC3RpbWVz"
      ; "dGFtcE1zEiYKD2N1cnJlbnRfdGFza19pZBgEIAEoCVINY3VycmVudFRhc2tJZCLLAQoMSGVhcnRiZWF0QWNrEiEKDHRpbWVzdGFt"
      ; "cF9tcxgBIAEoA1ILdGltZXN0YW1wTXMSLAoSYWN0aXZlX2FnZW50X2NvdW50GAIgASgFUhBhY3RpdmVBZ2VudENvdW50EiwKEnBl"
      ; "bmRpbmdfdGFza19jb3VudBgDIAEoBVIQcGVuZGluZ1Rhc2tDb3VudBI8CgpkaXJlY3RpdmVzGAQgAygLMhwubWFzYy53b3Jrc3Bh"
      ; "Y2UudjEuRGlyZWN0aXZlUgpkaXJlY3RpdmVzImsKCURpcmVjdGl2ZRIWCgVwYXVzZRgBIAEoCEgAUgVwYXVzZRIYCgZ3YWtldXAY"
      ; "AiABKAhIAFIGd2FrZXVwEiQKDWNsYWltX3Rhc2tfaWQYAyABKAlIAFILY2xhaW1UYXNrSWRCBgoEa2luZCKOAQoQU3Vic2NyaWJl"
      ; "UmVxdWVzdBIdCgphZ2VudF9uYW1lGAEgASgJUglhZ2VudE5hbWUSHQoKc2Vzc2lvbl9pZBgCIAEoCVIJc2Vzc2lvbklkEh8KC2V2"
      ; "ZW50X3R5cGVzGAMgAygJUgpldmVudFR5cGVzEhsKCXNpbmNlX3NlcRgEIAEoA1IIc2luY2VTZXEioQEKBUV2ZW50EhAKA3NlcRgB"
      ; "IAEoA1IDc2VxEh0KCmV2ZW50X3R5cGUYAiABKAlSCWV2ZW50VHlwZRIhCgxzb3VyY2VfYWdlbnQYAyABKAlSC3NvdXJjZUFnZW50"
      ; "EiEKDHRpbWVzdGFtcF9tcxgEIAEoA1ILdGltZXN0YW1wTXMSIQoMcGF5bG9hZF9qc29uGAUgASgJUgtwYXlsb2FkSnNvbiKTAQoP"
      ; "VG9vbENhbGxSZXF1ZXN0Eh0KCmFnZW50X25hbWUYASABKAlSCWFnZW50TmFtZRIdCgpzZXNzaW9uX2lkGAIgASgJUglzZXNzaW9u"
      ; "SWQSGwoJdG9vbF9uYW1lGAMgASgJUgh0b29sTmFtZRIlCg5hcmd1bWVudHNfanNvbhgEIAEoCVINYXJndW1lbnRzSnNvbiKRAQoQ"
      ; "VG9vbENhbGxSZXNwb25zZRIYCgdzdWNjZXNzGAEgASgIUgdzdWNjZXNzEh8KC3Jlc3VsdF9qc29uGAIgASgJUgpyZXN1bHRKc29u"
      ; "EiMKDWVycm9yX21lc3NhZ2UYAyABKAlSDGVycm9yTWVzc2FnZRIdCgplcnJvcl9jb2RlGAQgASgFUgllcnJvckNvZGUiZwoQQnJv"
      ; "YWRjYXN0UmVxdWVzdBIdCgphZ2VudF9uYW1lGAEgASgJUglhZ2VudE5hbWUSGAoHbWVzc2FnZRgCIAEoCVIHbWVzc2FnZRIaCght"
      ; "ZW50aW9ucxgDIAMoCVIIbWVudGlvbnMizAIKEUJyb2FkY2FzdFJlc3BvbnNlEhgKB3N1Y2Nlc3MYASABKAhSB3N1Y2Nlc3MSEAoD"
      ; "c2VxGAIgASgDUgNzZXESIgoKcmVxdWVzdF9pZBgDIAEoCUgAUglyZXF1ZXN0SWSIAQESJwoPZGVsaXZlcnlfc3RhdHVzGAQgASgJ"
      ; "Ug5kZWxpdmVyeVN0YXR1cxIsCg9kZWxpdmVyeV9yZWFzb24YBSABKAlIAVIOZGVsaXZlcnlSZWFzb26IAQESQAocd29ya3NwYWNl"
      ; "X3BlcnNpc3RlbmNlX3N0YXR1cxgGIAEoCVIad29ya3NwYWNlUGVyc2lzdGVuY2VTdGF0dXMSKwoRcmV0cnlfZGlzcG9zaXRpb24Y"
      ; "ByABKAlSEHJldHJ5RGlzcG9zaXRpb25CDQoLX3JlcXVlc3RfaWRCEgoQX2RlbGl2ZXJ5X3JlYXNvbiIPCg1TdGF0dXNSZXF1ZXN0"
      ; "IsUBCg5TdGF0dXNSZXNwb25zZRI0CgZhZ2VudHMYASADKAsyHC5tYXNjLndvcmtzcGFjZS52MS5BZ2VudEluZm9SBmFnZW50cxIx"
      ; "CgV0YXNrcxgCIAMoCzIbLm1hc2Mud29ya3NwYWNlLnYxLlRhc2tJbmZvUgV0YXNrcxIjCg1tZXNzYWdlX2NvdW50GAMgASgFUgxt"
      ; "ZXNzYWdlQ291bnQSJQoOd29ya3NwYWNlX3BhdGgYBCABKAlSDXdvcmtzcGFjZVBhdGgi3gEKCUFnZW50SW5mbxISCgRuYW1lGAEg"
      ; "ASgJUgRuYW1lEhYKBnN0YXR1cxgCIAEoCVIGc3RhdHVzEiIKDGNhcGFiaWxpdGllcxgDIAMoCVIMY2FwYWJpbGl0aWVzEioKEWxh"
      ; "c3RfaGVhcnRiZWF0X21zGAQgASgDUg9sYXN0SGVhcnRiZWF0TXMSLQoTc2Vzc2lvbl9ib3VuZF9hdF9tcxgFIAEoA1IQc2Vzc2lv"
      ; "bkJvdW5kQXRNcxImCg9jdXJyZW50X3Rhc2tfaWQYBiABKAlSDWN1cnJlbnRUYXNrSWQihQEKCFRhc2tJbmZvEg4KAmlkGAEgASgJ"
      ; "UgJpZBIUCgV0aXRsZRgCIAEoCVIFdGl0bGUSFgoGc3RhdHVzGAMgASgJUgZzdGF0dXMSHwoLYXNzaWduZWRfdG8YBCABKAlSCmFz"
      ; "c2lnbmVkVG8SGgoIcHJpb3JpdHkYBSABKAVSCHByaW9yaXR5MrADCg1NYXNjV29ya3NwYWNlElIKCUhlYXJ0YmVhdBIgLm1hc2Mu"
      ; "d29ya3NwYWNlLnYxLkhlYXJ0YmVhdFBpbmcaHy5tYXNjLndvcmtzcGFjZS52MS5IZWFydGJlYXRBY2soATABEkwKCVN1YnNjcmli"
      ; "ZRIjLm1hc2Mud29ya3NwYWNlLnYxLlN1YnNjcmliZVJlcXVlc3QaGC5tYXNjLndvcmtzcGFjZS52MS5FdmVudDABElMKCFRvb2xD"
      ; "YWxsEiIubWFzYy53b3Jrc3BhY2UudjEuVG9vbENhbGxSZXF1ZXN0GiMubWFzYy53b3Jrc3BhY2UudjEuVG9vbENhbGxSZXNwb25z"
      ; "ZRJWCglCcm9hZGNhc3QSIy5tYXNjLndvcmtzcGFjZS52MS5Ccm9hZGNhc3RSZXF1ZXN0GiQubWFzYy53b3Jrc3BhY2UudjEuQnJv"
      ; "YWRjYXN0UmVzcG9uc2USUAoJR2V0U3RhdHVzEiAubWFzYy53b3Jrc3BhY2UudjEuU3RhdHVzUmVxdWVzdBohLm1hc2Mud29ya3Nw"
      ; "YWNlLnYxLlN0YXR1c1Jlc3BvbnNlYgZwcm90bzM="
      ]
  ;;

  let grpc_health_descriptor = Base64.decode_exn grpc_health_descriptor_b64
  let grpc_reflection_descriptor = Base64.decode_exn grpc_reflection_descriptor_b64

  let grpc_reflection_v1alpha_descriptor =
    Base64.decode_exn grpc_reflection_v1alpha_descriptor_b64
  ;;

  let grpc_masc_descriptor = Base64.decode_exn grpc_masc_descriptor_b64

  let health_proto_filenames =
    [ "grpc/health/v1/health.proto"; "grpc-health.proto"; "health.proto" ]
  ;;

  let reflection_proto_filenames =
    [ "grpc/reflection/v1/reflection.proto"
    ; "grpc_reflection_v1.proto"
    ; "reflection.proto"
    ]
  ;;

  let reflection_v1alpha_proto_filenames =
    [ "reflection_v1alpha.proto"; "grpc/reflection/v1alpha/reflection.proto" ]
  ;;

  let masc_proto_filenames = [ "masc_workspace.proto" ]

  let health_symbols =
    [ "grpc.health.v1.Health"
    ; "grpc.health.v1.Health.Check"
    ; "grpc.health.v1.Health.Watch"
    ; "grpc.health.v1.HealthCheckRequest"
    ; "grpc.health.v1.HealthCheckResponse"
    ; "grpc.health.v1.HealthCheckResponse.ServingStatus"
    ]
  ;;

  let reflection_symbols =
    [ reflection_v1_service_name
    ; reflection_v1_service_name ^ ".ServerReflectionInfo"
    ; "grpc.reflection.v1.ServerReflectionRequest"
    ; "grpc.reflection.v1.ServerReflectionResponse"
    ; "grpc.reflection.v1.FileDescriptorResponse"
    ; "grpc.reflection.v1.ListServiceResponse"
    ; "grpc.reflection.v1.ServiceResponse"
    ; "grpc.reflection.v1.ErrorResponse"
    ; "grpc.reflection.v1.ExtensionRequest"
    ; "grpc.reflection.v1.ExtensionNumberResponse"
    ]
  ;;

  let reflection_v1alpha_symbols =
    [ reflection_v1alpha_service_name
    ; reflection_v1alpha_service_name ^ ".ServerReflectionInfo"
    ; "grpc.reflection.v1alpha.ServerReflectionRequest"
    ; "grpc.reflection.v1alpha.ServerReflectionResponse"
    ; "grpc.reflection.v1alpha.FileDescriptorResponse"
    ; "grpc.reflection.v1alpha.ListServiceResponse"
    ; "grpc.reflection.v1alpha.ServiceResponse"
    ; "grpc.reflection.v1alpha.ErrorResponse"
    ; "grpc.reflection.v1alpha.ExtensionRequest"
    ; "grpc.reflection.v1alpha.ExtensionNumberResponse"
    ]
  ;;

  let masc_symbols = [ Masc_grpc_service.service_name ]

  let decode_varint (bytes : string) (pos : int ref) : int =
    let result = ref 0 in
    let shift = ref 0 in
    let done_ = ref false in
    while !pos < String.length bytes && not !done_ do
      let byte = Char.code bytes.[!pos] in
      if !shift >= Sys.int_size then invalid_arg "reflection varint overflow";
      incr pos;
      result := !result lor ((byte land 0x7f) lsl !shift);
      shift := !shift + 7;
      if byte land 0x80 = 0 then done_ := true
    done;
    if not !done_ then invalid_arg "reflection truncated varint";
    !result
  ;;

  let encode_varint (n : int) : string =
    if n < 0
    then invalid_arg "reflection negative varint"
    else if n = 0
    then "\x00"
    else (
      let buf = Buffer.create 10 in
      let n = ref n in
      while !n > 0 do
        let byte = !n land 0x7f in
        n := !n lsr 7;
        if !n > 0
        then Buffer.add_char buf (Char.chr (byte lor 0x80))
        else Buffer.add_char buf (Char.chr byte)
      done;
      Buffer.contents buf)
  ;;

  let encode_length_delimited (field_num : int) (data : string) : string =
    let tag = (field_num lsl 3) lor 2 in
    encode_varint tag ^ encode_varint (String.length data) ^ data
  ;;

  let encode_string_field (field_num : int) (s : string) : string =
    encode_length_delimited field_num s
  ;;

  let parse_request (data : string) : request =
    if String.length data = 0
    then Unknown
    else (
      let pos = ref 0 in
      let result = ref Unknown in
      while !pos < String.length data do
        let tag = decode_varint data pos in
        let field_num = tag lsr 3 in
        let wire_type = tag land 7 in
        match wire_type with
        | 2 ->
          let len = decode_varint data pos in
          if !pos + len > String.length data
          then invalid_arg "reflection truncated length-delimited field";
          let value = String.sub data !pos len in
          pos := !pos + len;
          (match field_num with
           | n when n = Wire.req_file_by_filename -> result := FileByFilename value
           | n when n = Wire.req_file_containing_symbol ->
             result := FileContainingSymbol value
           | n when n = Wire.req_list_services -> result := ListServices
           | _ ->
             Log.Server.warn "masc_grpc_server: unknown reflection field_num %d" field_num)
        | 0 ->
          let _ = decode_varint data pos in
          ()
        | 1 ->
          if !pos + 8 > String.length data
          then invalid_arg "reflection truncated fixed64 field";
          pos := !pos + 8
        | _ ->
          if wire_type = 5
          then (
            if !pos + 4 > String.length data
            then invalid_arg "reflection truncated fixed32 field";
            pos := !pos + 4)
          else pos := String.length data
      done;
      !result)
  ;;

  let encode_list_services_response (services : string list) : string =
    let buf = Buffer.create 256 in
    List.iter
      (fun name ->
         let msg = encode_string_field Wire.service_name name in
         Buffer.add_string buf (encode_length_delimited Wire.list_service_service msg))
      services;
    let list_response = Buffer.contents buf in
    encode_length_delimited Wire.resp_list_services_response list_response
  ;;

  let with_original_request ~(request : string) (payload : string) : string =
    encode_length_delimited Wire.resp_original_request request ^ payload
  ;;

  let encode_error_response (code : int) (message : string) : string =
    let error_msg =
      encode_varint ((Wire.error_code lsl 3) lor 0)
      ^ encode_varint code
      ^ encode_string_field Wire.error_message message
    in
    encode_length_delimited Wire.resp_error_response error_msg
  ;;

  let encode_file_descriptor_response (descriptors : string list) : string =
    let buf = Buffer.create 4096 in
    List.iter
      (fun d ->
         Buffer.add_string buf (encode_length_delimited Wire.file_descriptor_proto d))
      descriptors;
    encode_length_delimited Wire.resp_file_descriptor_response (Buffer.contents buf)
  ;;

  let health_descriptor_response () =
    encode_file_descriptor_response [ grpc_health_descriptor ]
  ;;

  let reflection_v1_descriptor_response () =
    encode_file_descriptor_response [ grpc_reflection_descriptor ]
  ;;

  let reflection_v1alpha_descriptor_response () =
    encode_file_descriptor_response [ grpc_reflection_v1alpha_descriptor ]
  ;;

  let masc_descriptor_response () =
    encode_file_descriptor_response [ grpc_masc_descriptor ]
  ;;

  let handles_health_symbol symbol =
    List.mem symbol health_symbols || String.starts_with ~prefix:"grpc.health.v1." symbol
  ;;

  let handles_health_filename filename = List.mem filename health_proto_filenames

  let handles_masc_symbol symbol =
    List.mem symbol masc_symbols || String.starts_with ~prefix:"masc.workspace.v1." symbol
  ;;

  let handles_masc_filename filename = List.mem filename masc_proto_filenames

  let handles_reflection_v1_symbol symbol =
    List.mem symbol reflection_symbols || String.starts_with ~prefix:"grpc.reflection.v1." symbol
  ;;

  let handles_reflection_v1alpha_symbol symbol =
    List.mem symbol reflection_v1alpha_symbols
    || String.starts_with ~prefix:"grpc.reflection.v1alpha." symbol
  ;;

  let handles_reflection_v1_filename filename =
    List.mem filename reflection_proto_filenames
  ;;

  let handles_reflection_v1alpha_filename filename =
    List.mem filename reflection_v1alpha_proto_filenames
  ;;

  let to_service ~service_name (server_ref : Grpc_eio.Server.t ref) : Grpc_eio.Service.t =
    let handle_reflection_bidi ~sw (request_stream : string Grpc_eio.Stream.t)
      : string Grpc_eio.Stream.t
      =
      let response_stream = Grpc_eio.Stream.create 16 in
      let process_loop () =
        Eio.Switch.run
        @@ fun loop_sw ->
        Eio.Switch.on_release loop_sw (fun () -> Grpc_eio.Stream.close response_stream);
        let rec loop () =
          let request_bytes = Grpc_eio.Stream.take request_stream in
          let services = Grpc_eio.Server.list_services !server_ref in
          let response_payload =
            try
              match parse_request request_bytes with
              | ListServices -> encode_list_services_response services
              | FileContainingSymbol symbol when handles_reflection_v1alpha_symbol symbol
                -> reflection_v1alpha_descriptor_response ()
              | FileByFilename filename when handles_reflection_v1alpha_filename filename
                -> reflection_v1alpha_descriptor_response ()
              | FileContainingSymbol symbol when handles_reflection_v1_symbol symbol ->
                reflection_v1_descriptor_response ()
              | FileByFilename filename when handles_reflection_v1_filename filename ->
                reflection_v1_descriptor_response ()
              | FileContainingSymbol symbol when handles_health_symbol symbol ->
                health_descriptor_response ()
              | FileByFilename filename when handles_health_filename filename ->
                health_descriptor_response ()
              | FileContainingSymbol symbol when handles_masc_symbol symbol ->
                masc_descriptor_response ()
              | FileByFilename filename when handles_masc_filename filename ->
                masc_descriptor_response ()
              | FileContainingSymbol symbol ->
                encode_error_response 5 (Printf.sprintf "Symbol not found: %s" symbol)
              | FileByFilename filename ->
                encode_error_response
                  5
                  (Printf.sprintf "FileDescriptor not available for: %s" filename)
              | Unknown -> encode_error_response 3 "Unknown request type"
            with
            | (Invalid_argument _ | Failure _) as exn ->
              encode_error_response
                3
                (Printf.sprintf
                   "Malformed reflection request: %s"
                   (Printexc.to_string exn))
          in
          let response = with_original_request ~request:request_bytes response_payload in
          Grpc_eio.Stream.add response_stream response;
          loop ()
        in
        try loop () with
        | End_of_file -> ()
      in
      Eio.Fiber.fork ~sw (fun () ->
        try process_loop () with
        | Eio.Cancel.Cancelled _ as e -> raise e
        | exn ->
          Log.Server.error
            "gRPC reflection process_loop crashed: %s"
            (Printexc.to_string exn));
      response_stream
    in
    Grpc_eio.Service.create service_name
    |> Grpc_eio.Service.add_bidi_streaming "ServerReflectionInfo" handle_reflection_bidi
  ;;
end

let create_server
      ~(port : int)
      ~(workspace_config : Workspace_utils_backend_setup.config)
      ~(tool_dispatcher :
         string ->
         string ->
         (string, Masc_grpc_types.tool_dispatch_error) result)
  : Grpc_eio.Server.t
  =
  let service =
    Masc_grpc_service.create_service ~workspace_config ~tool_dispatcher
  in
  let health = Grpc_eio.Health.create ~default_status:Grpc_eio.Health.Serving () in
  Grpc_eio.Health.register_service health ~service:Masc_grpc_service.service_name;
  Grpc_eio.Health.set_status
    health
    ~service:Masc_grpc_service.service_name
    Grpc_eio.Health.Serving;
  Grpc_eio.Health.register_service health ~service:"grpc.health.v1.Health";
  Grpc_eio.Health.set_status
    health
    ~service:"grpc.health.v1.Health"
    Grpc_eio.Health.Serving;
  let server =
    Grpc_eio.Server.create
      ~config:
        { Grpc_eio.Server.default_config with port; host = Env_config_core.masc_host () }
      ()
  in
  let server_ref = ref server in
  let reflection_service_v1 =
    Reflection_bridge.to_service
      ~service_name:Reflection_bridge.reflection_v1_service_name
      server_ref
  in
  let reflection_service_v1alpha =
    Reflection_bridge.to_service
      ~service_name:Reflection_bridge.reflection_v1alpha_service_name
      server_ref
  in
  let auth_interceptor =
    Grpc_eio.Interceptor.make
      ~name:"masc_rpc_auth"
      (fun (ctx : Grpc_eio.Interceptor.context) next ->
         let headers = H2.Headers.of_list ctx.metadata in
         let raw_token_opt =
           match H2.Headers.get headers Server_auth.authorization_header_name with
           | Some raw ->
             let trimmed = String.trim raw in
             if String.length trimmed > 7
                && String.equal
                     (String.lowercase_ascii (String.sub trimmed 0 7))
                     "bearer "
             then (
               let tok = String.trim (String.sub trimmed 7 (String.length trimmed - 7)) in
               if tok = "" then None else Some tok)
             else None
           | None ->
             (match H2.Headers.get headers Server_auth.internal_token_header_name with
              | Some raw ->
                let tok = String.trim raw in
                if tok = "" then None else Some tok
              | None -> None)
         in
         let identity =
           match raw_token_opt with
           | None ->
             { Server_grpc_listener.auth_token = None
             ; internal_keeper = false
             ; resolved_agent_name = None
             ; can_broadcast = false
             }
           | Some tok ->
             let internal_keeper =
               Option.is_some
                 (Auth.internal_keeper_bearer workspace_config.base_path ~token:tok)
             in
             { Server_grpc_listener.auth_token = Some tok
             ; internal_keeper
             ; resolved_agent_name = None
             ; can_broadcast = false
             }
         in
         (* The listen-level authorize_request already resolved this bearer
            into name and broadcast capability; keep it rather than
            shadowing it with this cheap raw-bearer view. *)
         (match Server_grpc_listener.current_auth_identity () with
          | Some outer ->
            Server_grpc_listener.with_rpc_auth_identity outer (fun () -> next ctx)
          | None ->
            Server_grpc_listener.with_rpc_auth_identity identity (fun () -> next ctx)))
  in
  let server =
    server
    |> Grpc_eio.Server.add_service (Grpc_eio.Health.to_service health)
    |> Grpc_eio.Server.add_service service
    |> Grpc_eio.Server.add_service reflection_service_v1
    |> Grpc_eio.Server.add_service reflection_service_v1alpha
    |> Grpc_eio.Server.with_interceptor auth_interceptor
    |> Grpc_eio.Server.with_interceptor (Grpc_eio.Interceptor.logging ())
  in
  server_ref := server;
  server
;;

let extract_bearer_from_h2_headers headers =
  match H2.Headers.get headers Server_auth.authorization_header_name with
  | Some raw ->
    let trimmed = String.trim raw in
    if String.length trimmed > 7
       && String.equal
            (String.lowercase_ascii (String.sub trimmed 0 7))
            "bearer "
    then
      let tok = String.trim (String.sub trimmed 7 (String.length trimmed - 7)) in
      if tok = "" then Error "Malformed Authorization header: empty bearer token"
      else Ok (Some (tok, false))
    else Error "Malformed Authorization header: expected Bearer <token>"
  | None ->
    (match H2.Headers.get headers Server_auth.internal_token_header_name with
     | Some raw ->
       let tok = String.trim raw in
       if tok = "" then Error "Malformed internal token header"
       else Ok (Some (tok, true))
     | None -> Ok None)
;;

let authorize_grpc_request ~base_path (req : H2.Request.t)
  : (Server_grpc_listener.rpc_auth_identity, string) result
  =
  if String.starts_with ~prefix:("/" ^ health_service_name ^ "/") req.target
  then
    Ok
      { Server_grpc_listener.auth_token = None
      ; internal_keeper = false
      ; resolved_agent_name = None
      ; can_broadcast = false
      }
  else
    let raw_auth_cfg = Auth.load_auth_config base_path in
    match
      Server_auth.ensure_strict_http_token_auth
        ~endpoint:"gRPC workspace RPCs"
        raw_auth_cfg
    with
    | Error msg -> Error ("Unauthorized: " ^ msg)
    | Ok auth_cfg ->
      match extract_bearer_from_h2_headers req.headers with
    | Error msg -> Error msg
    | Ok None ->
      if not auth_cfg.Masc_domain.enabled
      then
        Ok
          { auth_token = None
          ; internal_keeper = false
          ; resolved_agent_name = None
          ; can_broadcast = false
          }
      else if (not auth_cfg.require_token) && not (Server_auth.http_auth_strict_enabled ())
      then (
        match
          Auth.check_permission
            base_path
            ~agent_name:"grpc"
            ~token:None
            ~permission:Masc_domain.CanReadState
        with
        | Ok () ->
          Ok
            { auth_token = None
            ; internal_keeper = false
            ; resolved_agent_name = None
            ; can_broadcast = false
            }
        | Error err -> Error (Masc_domain.masc_error_to_string err))
      else Error "Unauthorized: bearer token required for gRPC workspace RPCs"
    | Ok (Some (raw_token, via_internal_header)) ->
      if not auth_cfg.Masc_domain.enabled
      then
        Ok
          { auth_token = Some raw_token
          ; internal_keeper = false
          ; resolved_agent_name = None
          ; can_broadcast = false
          }
      else (
        match Auth.internal_keeper_bearer base_path ~token:raw_token with
        | Some internal ->
          (match
             Auth.resolve_role_of_resolved_bearer
               base_path
               ~auth_cfg
               ~token:raw_token
               internal
           with
           | Ok role when Masc_domain.has_permission role Masc_domain.CanReadState ->
             Ok
               { auth_token = Some raw_token
               ; internal_keeper = true
               ; resolved_agent_name = None
               ; can_broadcast =
                   Masc_domain.has_permission role Masc_domain.CanBroadcast
               }
           | Ok _ -> Error "Forbidden: gRPC endpoint requires CanReadState"
           | Error err -> Error (Masc_domain.masc_error_to_string err))
        | None when via_internal_header ->
          Error "Unauthorized: invalid internal keeper token"
        | None ->
          (match Auth.find_token_credential base_path ~token:raw_token with
           | Error err -> Error (Masc_domain.masc_error_to_string err)
           | Ok credential ->
             let agent_name =
               (Auth.token_credential_agent_credential credential).Masc_domain.agent_name
             in
             let resolved = Auth.token_credential_bearer credential in
             (match
                Result.bind
                  (Auth.resolve_role_of_resolved_bearer
                     base_path
                     ~auth_cfg
                     ~token:raw_token
                     resolved)
                  (fun role ->
                    match
                      Auth.authorize_permission_for_role
                        ~agent_name
                        ~role
                        ~permission:Masc_domain.CanReadState
                    with
                    | Ok () ->
                      Ok
                        (agent_name, Masc_domain.has_permission role Masc_domain.CanBroadcast)
                    | Error _ as error -> error)
              with
              | Ok (resolved_agent_name, can_broadcast) ->
                Ok
                  { auth_token = Some raw_token
                  ; internal_keeper = false
                  ; resolved_agent_name = Some resolved_agent_name
                  ; can_broadcast
                  }
              | Error err -> Error (Masc_domain.masc_error_to_string err))))
;;

(** Start the gRPC workspace server.

    Runs in a forked fiber. Does not block the caller.

    @param sw Eio switch for structured concurrency.
    @param env Eio environment (for network access).
    @param workspace_config The MASC workspace configuration.
    @param tool_dispatcher Function that dispatches tool calls. *)
let start
      ~(sw : Eio.Switch.t)
      ~(env : Eio_unix.Stdenv.base)
      ~(workspace_config : Workspace_utils_backend_setup.config)
      ~(tool_dispatcher :
         string ->
         string ->
         (string, Masc_grpc_types.tool_dispatch_error) result)
  : unit
  =
  if not (is_enabled ())
  then (
    Transport_metrics.set_grpc_listener_state Disabled;
    Log.Server.info "gRPC transport disabled (set MASC_GRPC_ENABLED=1 to enable)")
  else (
    let port = configured_port () in
    (* Shared by both listeners; creation failures keep the previous
       fiber-body semantics (Failed state, no fork). *)
    let server =
      try Some (create_server ~port ~workspace_config ~tool_dispatcher)
      with
      | Eio.Cancel.Cancelled _ as exn ->
          Transport_metrics.set_grpc_listener_state Stopped;
          raise exn
      | exn ->
          Transport_metrics.set_grpc_listener_state (Failed Initialization_failed);
          Log.Server.error "gRPC server initialization failed: %s" (Printexc.to_string exn);
          None
    in
    (match server with
    | None -> ()
    | Some server ->
        (* Optional second listener: the workspace unix-domain socket for
           separate-process workers. Shares the handler and the TCP
           server's auth identity; disabled until a client can dial it. *)
        (if Env_config.Transport.grpc_uds_enabled ()
         then
           Eio.Fiber.fork ~sw (fun () ->
             match
               Grpc_uds.serve
                 ~authorize_request:
                   (authorize_grpc_request ~base_path:workspace_config.base_path)
                 ~env
                 ~base_path:workspace_config.base_path
                 server
             with
             | Ok () -> ()
             | Error failure ->
                 Log.Server.error "gRPC workspace transport unavailable on unix socket: %s"
                   (Printexc.to_string failure.cause)));
        Eio.Fiber.fork ~sw (fun () ->
      try
        Transport_metrics.set_grpc_listener_state Binding;
        Log.Server.info
          "gRPC workspace server binding loopback port %d (health + reflection enabled)"
          port;
        match
          Server_grpc_listener.serve
            ~authorize_request:
              (authorize_grpc_request ~base_path:workspace_config.base_path)
            ~env
            ~port
            server
        with
        | Ok () -> ()
        | Error failure ->
            Log.Server.error "gRPC workspace transport unavailable on loopback:%d: %s"
              port (Printexc.to_string failure.cause)
      with
      | Eio.Cancel.Cancelled _ as exn ->
          Transport_metrics.set_grpc_listener_state Stopped;
          raise exn
      | exn ->
          Transport_metrics.set_grpc_listener_state (Failed Initialization_failed);
          Log.Server.error "gRPC server initialization failed: %s" (Printexc.to_string exn))))
;;
