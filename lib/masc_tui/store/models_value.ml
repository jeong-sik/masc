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

let answer_limit settings name =
  Option.bind (job_named settings name) (fun j -> j.max_output_tokens)

let tokens = function None -> "" | Some count -> Models_words.exact_tokens count

let now settings = function
  | Name_of_new_order -> ""
  | Name_of_order order -> order
  | Context_of_order order ->
      tokens (Option.bind (order_named settings order) (fun o -> o.context_limit))
  | Context_of_every_order -> tokens settings.context_cap
  | Label_of_account name ->
      Option.fold ~none:"" ~some:(fun (_, (a : account)) -> a.label)
        (Models_words.account_named settings name)
  | Calls_of_account name ->
      Option.bind (Models_words.account_named settings name) (fun (_, (a : account)) ->
          a.max_concurrent)
      |> Option.fold ~none:"" ~some:string_of_int
  | Answer_of_job name -> tokens (answer_limit settings name)

(* {1 Words} *)

let title settings = function
  | Name_of_new_order -> Say.make ~ko:"새 순서 이름" ~en:"New order name"
  | Name_of_order order ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서 새 이름" order)
        ~en:(Printf.sprintf "Rename “%s”" order)
  | Context_of_order order ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서 컨텍스트 상한" order)
        ~en:(Printf.sprintf "Context limit for “%s”" order)
  | Context_of_every_order ->
      Say.make ~ko:"기본 컨텍스트 상한" ~en:"Default context limit"
  | Label_of_account account ->
      let account = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정 새 이름" account)
        ~en:(Printf.sprintf "Rename “%s”" account)
  | Calls_of_account account ->
      let account = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정 동시 호출 제한" account)
        ~en:(Printf.sprintf "Concurrency limit for “%s”" account)
  | Answer_of_job job ->
      let job = Models_words.owner (In_job job) in
      Say.make ~ko:(job.ko ^ " 출력 길이")
        ~en:(Printf.sprintf "Max output length for %s" job.en)

let context =
  Say.make ~ko:"컨텍스트는 모델이 한 번에 읽을 수 있는 토큰 양입니다."
    ~en:"Context is how many tokens a model can read at once."

let note (settings : Wire_models.t) = function
  | Name_of_new_order when settings.orders = [] ->
      let name = Models_edit.first_order in
      Some
        (Say.make
           ~ko:(Printf.sprintf "비워 두면 이름은 「%s」입니다." name)
           ~en:(Printf.sprintf "If left empty, it will be named “%s”." name))
  | Name_of_new_order ->
      Some
        (Say.make ~ko:"비워 두면 첫 모델의 이름을 사용합니다."
           ~en:"If left empty, it uses the name of the first model.")
  | Name_of_order _ | Label_of_account _ -> None
  | Context_of_order name ->
      let how =
        match order_named settings name with
        | Some { context_limit = None; window = Some window; _ } ->
            let window = Models_words.tokens window in
            Say.make
              ~ko:
                (Printf.sprintf
                   "지금은 %s까지 사용합니다. 줄이려면 같은 형식으로 더 작은 값을 입력하세요." window)
              ~en:
                (Printf.sprintf
                   "It uses up to %s now. For less, enter a smaller value written the same way."
                   window)
        | Some { context_limit = Some _; _ } | Some { window = None; _ } | None ->
            Say.make ~ko:"비워 두면 기본 상한을 따릅니다."
              ~en:"If left empty, it uses the default context limit."
      in
      Some (Say.concat ~sep:" " [ context; how ])
  | Context_of_every_order ->
      Some
        (Say.concat ~sep:" "
           [
             context;
             Say.make ~ko:"비워 두면 각 모델의 최대 컨텍스트를 사용합니다."
               ~en:"If left empty, each model uses its full context limit.";
           ])
  | Calls_of_account name -> (
      match Models_words.account_named settings name with
      | Some ({ kind = Client; _ }, _) ->
          Some
            (Say.make
               ~ko:
                 "내부 작업이 이 계정으로 동시에 보낼 수 있는 요청 수입니다. Keeper 응답은 \
                  포함되지 않습니다. 비워 두면 내부 작업은 이 계정을 사용하지 않습니다."
               ~en:
                 "Maximum concurrent requests internal jobs can send to this account. Keeper \
                  turns are not counted. If left empty, internal jobs will not use this account.")
      | Some ({ kind = Api; _ }, _) | None ->
          Some
            (Say.make ~ko:"이 계정으로 동시에 보낼 수 있는 최대 요청 수입니다. 비워 두면 제한을 두지 않습니다."
               ~en:"Maximum concurrent requests for this account. Leave empty for no limit."))
  | Answer_of_job name ->
      let how =
        match answer_limit settings name with
        | None -> Say.make ~ko:"8k처럼 입력하세요." ~en:"Enter a value such as 8k."
        | Some _ ->
            Say.make ~ko:"비워 두면 모델 기본값을 따릅니다. 출력 길이 설정이 필수인 작업도 있습니다."
              ~en:"If left empty, the model default is used. Some jobs require an explicit limit."
      in
      Some
        (Say.concat ~sep:" "
           [
             Say.make ~ko:"한 번 호출할 때 허용하는 최대 출력 길이입니다. 토큰 단위로 입력합니다."
               ~en:"Maximum output length per call, in tokens.";
             how;
           ])

(* {1 Reading what was written} *)

type reading =
  | Same
  | Change of Models_edit.t
  | Named of string option
  | Unreadable of Say.t

let name_taken =
  Say.make ~ko:"이미 사용 중인 이름입니다." ~en:"An order with this name already exists."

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
        (Say.make ~ko:"200k, 1M, 262144처럼 입력해 주세요."
           ~en:"Enter a value such as 200k, 1M, or 262144.")

let read settings value ~opened_with text =
  match value with
  | Name_of_new_order -> read_order_name settings text (fun name -> Named name)
  | Name_of_order _ | Context_of_order _ | Context_of_every_order | Label_of_account _
  | Calls_of_account _ | Answer_of_job _
    when String.equal text opened_with ->
      Same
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
      let limit max_concurrent =
        Change (Set (Limit_account { account; max_concurrent }))
      in
      match String.trim text, int_of_string_opt (String.trim text) with
      | text, _ when String.equal text (now settings value) -> Same
      | "", _ -> limit None
      | _, Some calls when calls > 0 -> limit (Some calls)
      | _, (Some _ | None) ->
          Unreadable
            (Say.make ~ko:"1 이상의 정수를 입력해 주세요." ~en:"Enter a whole number of 1 or greater."))
  | Answer_of_job job -> (
      let limit max_output_tokens =
        Change (Set (Limit_job { job; max_output_tokens }))
      in
      match String.trim text, Models_words.read_tokens text with
      | text, _ when String.equal text (now settings value) -> Same
      | "", _ -> limit None
      | _, (Some _ as count) -> limit count
      | _, None ->
          Unreadable
            (Say.make ~ko:"8k, 16000처럼 입력해 주세요." ~en:"Enter a value such as 8k or 16000."))
