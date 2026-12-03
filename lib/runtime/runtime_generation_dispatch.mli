type config = private {
  origin : string; authority_id : string; token_file : string;
  state_dir : string; timeout_s : float
} [@@deriving show, eq]
val config : origin:string -> authority_id:string -> token_file:string -> state_dir:string ->
  timeout_s:float -> (config, string) result
val bind : config -> account:Llm_provider.Provider_config.Admission_account.t ->
  Llm_provider.Generation_dispatch.authority

type operation = Claim | Settle
type post = operation -> Yojson.Safe.t -> (int * Yojson.Safe.t, string) result
module For_testing : sig
  val bind : post:post -> config -> account:Llm_provider.Provider_config.Admission_account.t ->
    Llm_provider.Generation_dispatch.authority
end
