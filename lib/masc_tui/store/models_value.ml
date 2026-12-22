open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

type t =
  | Name_of_new_order
  | Name_of_order of string
  | Context_of_order of string
  | Context_of_every_order
  | Label_of_account of string
  | Calls_of_account of string
  | Answer_of_job of string

(* {1 What the settings say now} *)

let order_named (settings : Wire_models.t) name =
  List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders

let job_named (settings : Wire_models.t) name =
  List.find_opt (fun (j : job) -> String.equal j.name name) settings.jobs

let account_named (settings : Wire_models.t) name =
  List.find_map
    (fun (s : service) ->
      Option.map
        (fun account -> (s, account))
        (List.find_opt (fun (a : account) -> String.equal a.name name) s.accounts))
    settings.services

let tokens = function None -> "" | Some count -> Models_words.tokens count

let now settings = function
  | Name_of_new_order -> ""
  | Name_of_order order -> order
  | Context_of_order order ->
      tokens (Option.bind (order_named settings order) (fun o -> o.context_limit))
  | Context_of_every_order -> tokens settings.context_cap
  | Label_of_account name ->
      Option.fold ~none:"" ~some:(fun (_, (a : account)) -> a.label)
        (account_named settings name)
  | Calls_of_account name ->
      Option.bind (account_named settings name) (fun (_, (a : account)) ->
          a.max_concurrent)
      |> Option.fold ~none:"" ~some:string_of_int
  | Answer_of_job name ->
      tokens (Option.bind (job_named settings name) (fun j -> j.max_output_tokens))

(* {1 Words} *)

let title settings = function
  | Name_of_new_order -> Say.make ~ko:"새 순서의 이름" ~en:"Name of the new order"
  | Name_of_order order ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서의 새 이름" order)
        ~en:(Printf.sprintf "New name of “%s”" order)
  | Context_of_order order ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서의 컨텍스트" order)
        ~en:(Printf.sprintf "Context of “%s”" order)
  | Context_of_every_order ->
      Say.make ~ko:"모든 순서의 컨텍스트 상한" ~en:"Context limit for all orders"
  | Label_of_account account ->
      let account = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정의 새 이름" account)
        ~en:(Printf.sprintf "New name of “%s”" account)
  | Calls_of_account account ->
      let account = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정이 한 번에 부르는 수" account)
        ~en:(Printf.sprintf "Calls “%s” takes at once" account)
  | Answer_of_job job ->
      let job = Models_words.owner (In_job job) in
      Say.make ~ko:(job.ko ^ "의 답 길이")
        ~en:(Printf.sprintf "Answer length of %s" job.en)

let context = Say.make ~ko:"컨텍스트는 모델이 한 번에 읽는 양입니다."
    ~en:"The context is how much a model reads at once."

let note settings = function
  | Name_of_new_order ->
      Some
        (Say.make ~ko:"비우면 첫 모델의 이름을 씁니다."
           ~en:"Left empty, it takes the name of its first model.")
  | Name_of_order _ | Label_of_account _ -> None
  | Context_of_order _ ->
      Some
        (Say.concat ~sep:" "
           [
             context;
             Say.make ~ko:"비우면 전체 상한을 따릅니다."
               ~en:"Left empty, it follows the limit for all orders.";
           ])
  | Context_of_every_order ->
      Some
        (Say.concat ~sep:" "
           [
             context;
             Say.make ~ko:"비우면 모델마다 받을 수 있는 만큼 씁니다."
               ~en:"Left empty, each model uses what it takes.";
           ])
  | Calls_of_account name -> (
      match account_named settings name with
      | Some ({ kind = Client; _ }, _) ->
          Some
            (Say.make
               ~ko:"내부 작업이 이 계정으로 한 번에 부르는 수입니다. Keeper의 답은 세지 않습니다."
               ~en:"How many calls internal jobs make on it at once. The answers of your Keepers are not counted.")
      | Some ({ kind = Api; _ }, _) | None ->
          Some
            (Say.make ~ko:"이 계정으로 한 번에 보내는 요청 수입니다."
               ~en:"How many requests go out on it at once."))
  | Answer_of_job _ ->
      Some
        (Say.make ~ko:"한 번 부를 때 받는 가장 긴 답입니다. 토큰으로 세고, 보통 8k로 둡니다."
           ~en:"The longest answer one call may give, in tokens. 8k is usual.")

(* {1 Reading what was written} *)

type reading =
  | Same
  | Change of Models_edit.t
  | Named of string option
  | Unreadable of Say.t

let name_taken =
  Say.make ~ko:"이미 있는 이름입니다." ~en:"There is already an order with this name."

let read_order_name settings text keep =
  match String.trim text with
  | "" -> keep None
  | name when Option.is_some (order_named settings name) -> Unreadable name_taken
  | name -> keep (Some name)

(* An empty text takes the limit away. *)
let read_context ~now text change =
  match String.trim text, Models_words.read_tokens text with
  | "", _ -> if now = None then Same else Change (change None)
  | _, Some count -> if now = Some count then Same else Change (change (Some count))
  | _, None ->
      Unreadable
        (Say.make ~ko:"200k, 1M, 262144 처럼 적어 주세요."
           ~en:"Write it like 200k, 1M or 262144.")

let read settings value text =
  match value with
  | Name_of_new_order -> read_order_name settings text (fun name -> Named name)
  | Name_of_order order when String.equal (String.trim text) order -> Same
  | Name_of_order order ->
      read_order_name settings text (function
        | None -> Same
        | Some name -> Change (Set (Rename_order { order; name })))
  | Context_of_order order ->
      let now = Option.bind (order_named settings order) (fun o -> o.context_limit) in
      read_context ~now text (fun tokens -> Limit_order { order; tokens })
  | Context_of_every_order ->
      read_context ~now:settings.context_cap text (fun tokens ->
          Set (Set_context_cap { tokens }))
  | Label_of_account account -> (
      match String.trim text with
      | "" -> Same
      | label when String.equal label (now settings value) -> Same
      | label -> Change (Set (Label_account { account; label })))
  | Calls_of_account account -> (
      match String.trim text, int_of_string_opt (String.trim text) with
      | "", _ -> Same
      | text, _ when String.equal text (now settings value) -> Same
      | _, Some max_concurrent when max_concurrent > 0 ->
          Change (Set (Limit_account { account; max_concurrent }))
      | _, (Some _ | None) ->
          Unreadable
            (Say.make ~ko:"1 이상인 수를 적어 주세요." ~en:"Write a whole number from 1 up."))
  | Answer_of_job job -> (
      match String.trim text, Models_words.read_tokens text with
      | "", _ -> Same
      | text, _ when String.equal text (now settings value) -> Same
      | _, Some max_output_tokens ->
          Change (Set (Limit_job { job; max_output_tokens }))
      | _, None ->
          Unreadable
            (Say.make ~ko:"8k, 16000 처럼 적어 주세요." ~en:"Write it like 8k or 16000."))
