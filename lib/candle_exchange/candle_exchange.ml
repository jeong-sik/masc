(* See candle_exchange.mli. *)

let ( let* ) = Result.bind

type account_id =
  | Central_mint
  | Keeper_wallet of string
  | Corp_treasury of string
  | Order_escrow of string

let account_id_to_string = function
  | Central_mint -> "central_mint"
  | Keeper_wallet id -> "keeper:" ^ id
  | Corp_treasury id -> "treasury:" ^ id
  | Order_escrow id -> "escrow:" ^ id
;;

module Account_map = Map.Make (struct
    type t = account_id

    let compare a b = String.compare (account_id_to_string a) (account_id_to_string b)
  end)

module String_map = Map.Make (String)

type order_side =
  | Bid
  | Ask

let order_side_to_string = function
  | Bid -> "bid"
  | Ask -> "ask"
;;

type journal_entry = {
  seq : int;
  debit : account_id;
  credit : account_id;
  amount_milli : Z.t;
  memo : string;
}

type trade_fill = {
  fill_seq : int;
  corp_id : string;
  maker_order_id : string;
  taker_order_id : string;
  buyer_id : string;
  seller_id : string;
  shares : Z.t;
  price_milli : Z.t;
}

type resting_order = {
  order_id : string;
  corp_id : string;
  trader_id : string;
  side : order_side;
  price_milli : Z.t;
  remaining_shares : Z.t;
  escrowed_milli : Z.t;
  placed_seq : int;
}

type corporation = {
  corp_id : string;
  charter_digest : string;
  quorum_bps : int;
  total_shares : Z.t;
  last_price_milli : Z.t option;
  cumulative_volume_shares : Z.t;
}

type dividend_payout = {
  holder_id : string;
  shares_held : Z.t;
  paid_milli : Z.t;
}

type error =
  | Empty_identifier of string
  | Non_positive_amount of string
  | Duplicate_corporation of string
  | Unknown_corporation of string
  | Duplicate_order_id of string
  | Unknown_order_id of string
  | Insufficient_milli of {
      account : account_id;
      required : Z.t;
      available : Z.t;
    }
  | Insufficient_shares of {
      corp_id : string;
      holder_id : string;
      required : Z.t;
      available : Z.t;
    }
  | Invalid_quorum_bps of int
  | Trial_balance_mismatch of {
      net_sum : Z.t;
    }

let error_to_string = function
  | Empty_identifier field -> Printf.sprintf "%s must not be empty" field
  | Non_positive_amount field -> Printf.sprintf "%s must be strictly positive" field
  | Duplicate_corporation id -> Printf.sprintf "corporation %s already exists" id
  | Unknown_corporation id -> Printf.sprintf "unknown corporation %s" id
  | Duplicate_order_id id -> Printf.sprintf "order %s already exists" id
  | Unknown_order_id id -> Printf.sprintf "unknown resting order %s" id
  | Insufficient_milli { account; required; available } ->
    Printf.sprintf
      "insufficient funds in %s: required %s milli, available %s milli"
      (account_id_to_string account)
      (Z.to_string required)
      (Z.to_string available)
  | Insufficient_shares { corp_id; holder_id; required; available } ->
    Printf.sprintf
      "insufficient %s shares for %s: required %s, available %s"
      corp_id
      holder_id
      (Z.to_string required)
      (Z.to_string available)
  | Invalid_quorum_bps bps ->
    Printf.sprintf "quorum %d bps must lie in 1..10000" bps
  | Trial_balance_mismatch { net_sum } ->
    Printf.sprintf "double-entry trial balance mismatch: net=%s" (Z.to_string net_sum)
;;

type corp_book = {
  meta : corporation;
  cap_table : Z.t String_map.t;
  orders : resting_order list;
}

type t = {
  next_journal_seq : int;
  next_order_seq : int;
  next_fill_seq : int;
  balances : Z.t Account_map.t;
  corps : corp_book String_map.t;
  journal_rev : journal_entry list;
}

let empty =
  { next_journal_seq = 1
  ; next_order_seq = 1
  ; next_fill_seq = 1
  ; balances = Account_map.empty
  ; corps = String_map.empty
  ; journal_rev = []
  }
;;

let check_non_empty field value =
  if String.equal (String.trim value) ""
  then Error (Empty_identifier field)
  else Ok ()
;;

let check_positive field value =
  if Z.compare value Z.zero <= 0
  then Error (Non_positive_amount field)
  else Ok ()
;;

let raw_balance account state =
  match Account_map.find_opt account state.balances with
  | Some amount -> amount
  | None -> Z.zero
;;

let set_raw_balance account amount state =
  { state with balances = Account_map.add account amount state.balances }
;;

let post_transfer ~from_account ~to_account ~amount_milli ~memo state =
  if Z.equal amount_milli Z.zero
  then Ok state
  else (
    let* () = check_positive "amount_milli" amount_milli in
    let source_bal = raw_balance from_account state in
    let* () =
      match from_account with
      | Central_mint -> Ok ()
      | Keeper_wallet _ | Corp_treasury _ | Order_escrow _ ->
        if Z.compare source_bal amount_milli < 0
        then
          Error
            (Insufficient_milli
               { account = from_account
               ; required = amount_milli
               ; available = source_bal
               })
        else Ok ()
    in
    let dest_bal = raw_balance to_account state in
    let entry =
      { seq = state.next_journal_seq
      ; debit = to_account
      ; credit = from_account
      ; amount_milli
      ; memo
      }
    in
    let state =
      state
      |> set_raw_balance from_account (Z.sub source_bal amount_milli)
      |> set_raw_balance to_account (Z.add dest_bal amount_milli)
    in
    Ok
      { state with
        next_journal_seq = state.next_journal_seq + 1
      ; journal_rev = entry :: state.journal_rev
      })
;;

let mint_to_keeper ~keeper_id ~amount_milli ~memo state =
  let* () = check_non_empty "keeper_id" keeper_id in
  let* () = check_positive "amount_milli" amount_milli in
  post_transfer
    ~from_account:Central_mint
    ~to_account:(Keeper_wallet keeper_id)
    ~amount_milli
    ~memo
    state
;;

let get_corp_book corp_id state =
  match String_map.find_opt corp_id state.corps with
  | Some book -> Ok book
  | None -> Error (Unknown_corporation corp_id)
;;

let credit_corp_treasury ~corp_id ~amount_milli ~memo state =
  let* _book = get_corp_book corp_id state in
  let* () = check_positive "amount_milli" amount_milli in
  post_transfer
    ~from_account:Central_mint
    ~to_account:(Corp_treasury corp_id)
    ~amount_milli
    ~memo
    state
;;

let add_shares holder_id delta cap_table =
  let current =
    match String_map.find_opt holder_id cap_table with
    | Some s -> s
    | None -> Z.zero
  in
  let updated = Z.add current delta in
  if Z.equal updated Z.zero
  then String_map.remove holder_id cap_table
  else String_map.add holder_id updated cap_table
;;

let remove_shares ~corp_id ~holder_id delta cap_table =
  let current =
    match String_map.find_opt holder_id cap_table with
    | Some s -> s
    | None -> Z.zero
  in
  if Z.compare current delta < 0
  then
    Error
      (Insufficient_shares
         { corp_id; holder_id; required = delta; available = current })
  else (
    let remaining = Z.sub current delta in
    let next_table =
      if Z.equal remaining Z.zero
      then String_map.remove holder_id cap_table
      else String_map.add holder_id remaining cap_table
    in
    Ok next_table)
;;

let incorporate
      ~corp_id
      ~charter_digest
      ?(quorum_bps = 5_000)
      ~founder_allocations
      ~seed_capital_from
      state
  =
  let* () = check_non_empty "corp_id" corp_id in
  let* () = check_non_empty "charter_digest" charter_digest in
  if quorum_bps < 1 || quorum_bps > 10_000
  then Error (Invalid_quorum_bps quorum_bps)
  else if String_map.mem corp_id state.corps
  then Error (Duplicate_corporation corp_id)
  else (
    let* cap_table, total_shares =
      List.fold_left
        (fun acc (holder_id, shares) ->
           let* table, sum = acc in
           let* () = check_non_empty "founder_id" holder_id in
           let* () = check_positive "founder_shares" shares in
           Ok (add_shares holder_id shares table, Z.add sum shares))
        (Ok (String_map.empty, Z.zero))
        founder_allocations
    in
    let* () = check_positive "total_shares" total_shares in
    let meta =
      { corp_id
      ; charter_digest
      ; quorum_bps
      ; total_shares
      ; last_price_milli = None
      ; cumulative_volume_shares = Z.zero
      }
    in
    let book = { meta; cap_table; orders = [] } in
    let state = { state with corps = String_map.add corp_id book state.corps } in
    List.fold_left
      (fun st_res (investor_id, contribution_milli) ->
         let* st = st_res in
         let* () = check_non_empty "investor_id" investor_id in
         let* () = check_positive "seed_capital" contribution_milli in
         post_transfer
           ~from_account:(Keeper_wallet investor_id)
           ~to_account:(Corp_treasury corp_id)
           ~amount_milli:contribution_milli
           ~memo:("seed:" ^ corp_id)
           st)
      (Ok state)
      seed_capital_from)
;;

let order_exists order_id state =
  String_map.exists
    (fun _corp_id book ->
       List.exists (fun (o : resting_order) -> String.equal o.order_id order_id) book.orders)
    state.corps
;;

let sort_asks asks =
  List.sort
    (fun (a : resting_order) (b : resting_order) ->
       match Z.compare a.price_milli b.price_milli with
       | 0 -> Int.compare a.placed_seq b.placed_seq
       | ord -> ord)
    asks
;;

let sort_bids bids =
  List.sort
    (fun (a : resting_order) (b : resting_order) ->
       match Z.compare b.price_milli a.price_milli with
       | 0 -> Int.compare a.placed_seq b.placed_seq
       | ord -> ord)
    bids
;;

let rec match_incoming_bid
          ~order_id
          ~corp_id
          ~buyer_id
          ~limit_price
          ~rem_shares
          ~rem_escrow
          ~state
          ~book
          ~fills_rev
          ~kept_asks_rev
  = function
  | [] ->
    Ok (rem_shares, rem_escrow, state, book, List.rev fills_rev, List.rev kept_asks_rev)
  | (ask : resting_order) :: rest_asks ->
    if Z.equal rem_shares Z.zero || Z.compare limit_price ask.price_milli < 0
    then
      Ok
        ( rem_shares
        , rem_escrow
        , state
        , book
        , List.rev fills_rev
        , List.rev_append kept_asks_rev (ask :: rest_asks) )
    else (
      let traded = Z.min rem_shares ask.remaining_shares in
      let exec_price = ask.price_milli in
      let notional = Z.mul traded exec_price in
      let price_improvement = Z.mul traded (Z.sub limit_price exec_price) in
      let* state =
        post_transfer
          ~from_account:(Order_escrow order_id)
          ~to_account:(Keeper_wallet ask.trader_id)
          ~amount_milli:notional
          ~memo:("fill:" ^ order_id ^ ":" ^ ask.order_id)
          state
      in
      let* state =
        if Z.compare price_improvement Z.zero > 0
        then
          post_transfer
            ~from_account:(Order_escrow order_id)
            ~to_account:(Keeper_wallet buyer_id)
            ~amount_milli:price_improvement
            ~memo:("price_improvement:" ^ order_id)
            state
        else Ok state
      in
      let cap_table = add_shares buyer_id traded book.cap_table in
      let meta =
        { book.meta with
          last_price_milli = Some exec_price
        ; cumulative_volume_shares =
            Z.add book.meta.cumulative_volume_shares traded
        }
      in
      let fill =
        { fill_seq = state.next_fill_seq
        ; corp_id
        ; maker_order_id = ask.order_id
        ; taker_order_id = order_id
        ; buyer_id
        ; seller_id = ask.trader_id
        ; shares = traded
        ; price_milli = exec_price
        }
      in
      let state = { state with next_fill_seq = state.next_fill_seq + 1 } in
      let book = { book with meta; cap_table } in
      let ask_rem = Z.sub ask.remaining_shares traded in
      let next_kept =
        if Z.equal ask_rem Z.zero
        then kept_asks_rev
        else { ask with remaining_shares = ask_rem } :: kept_asks_rev
      in
      match_incoming_bid
        ~order_id
        ~corp_id
        ~buyer_id
        ~limit_price
        ~rem_shares:(Z.sub rem_shares traded)
        ~rem_escrow:(Z.sub rem_escrow (Z.add notional price_improvement))
        ~state
        ~book
        ~fills_rev:(fill :: fills_rev)
        ~kept_asks_rev:next_kept
        rest_asks)
;;

let rec match_incoming_ask
          ~order_id
          ~corp_id
          ~seller_id
          ~limit_price
          ~rem_shares
          ~state
          ~book
          ~fills_rev
          ~kept_bids_rev
  = function
  | [] -> Ok (rem_shares, state, book, List.rev fills_rev, List.rev kept_bids_rev)
  | (bid : resting_order) :: rest_bids ->
    if Z.equal rem_shares Z.zero || Z.compare bid.price_milli limit_price < 0
    then
      Ok
        ( rem_shares
        , state
        , book
        , List.rev fills_rev
        , List.rev_append kept_bids_rev (bid :: rest_bids) )
    else (
      let traded = Z.min rem_shares bid.remaining_shares in
      let exec_price = bid.price_milli in
      let notional = Z.mul traded exec_price in
      let* state =
        post_transfer
          ~from_account:(Order_escrow bid.order_id)
          ~to_account:(Keeper_wallet seller_id)
          ~amount_milli:notional
          ~memo:("fill:" ^ bid.order_id ^ ":" ^ order_id)
          state
      in
      let cap_table = add_shares bid.trader_id traded book.cap_table in
      let meta =
        { book.meta with
          last_price_milli = Some exec_price
        ; cumulative_volume_shares =
            Z.add book.meta.cumulative_volume_shares traded
        }
      in
      let fill =
        { fill_seq = state.next_fill_seq
        ; corp_id
        ; maker_order_id = bid.order_id
        ; taker_order_id = order_id
        ; buyer_id = bid.trader_id
        ; seller_id
        ; shares = traded
        ; price_milli = exec_price
        }
      in
      let state = { state with next_fill_seq = state.next_fill_seq + 1 } in
      let book = { book with meta; cap_table } in
      let bid_rem_shares = Z.sub bid.remaining_shares traded in
      let bid_rem_escrow = Z.sub bid.escrowed_milli notional in
      let next_kept =
        if Z.equal bid_rem_shares Z.zero
        then kept_bids_rev
        else
          { bid with
            remaining_shares = bid_rem_shares
          ; escrowed_milli = bid_rem_escrow
          }
          :: kept_bids_rev
      in
      match_incoming_ask
        ~order_id
        ~corp_id
        ~seller_id
        ~limit_price
        ~rem_shares:(Z.sub rem_shares traded)
        ~state
        ~book
        ~fills_rev:(fill :: fills_rev)
        ~kept_bids_rev:next_kept
        rest_bids)
;;

let place_limit_order
      ~order_id
      ~corp_id
      ~trader_id
      ~side
      ~price_milli
      ~shares
      state
  =
  let* () = check_non_empty "order_id" order_id in
  let* () = check_non_empty "trader_id" trader_id in
  let* () = check_positive "price_milli" price_milli in
  let* () = check_positive "shares" shares in
  if order_exists order_id state
  then Error (Duplicate_order_id order_id)
  else (
    let* book = get_corp_book corp_id state in
    let resting_bids, resting_asks =
      List.partition
        (fun (o : resting_order) ->
           match o.side with
           | Bid -> true
           | Ask -> false)
        book.orders
    in
    let placed_seq = state.next_order_seq in
    let state = { state with next_order_seq = placed_seq + 1 } in
    match side with
    | Bid ->
      let max_notional = Z.mul price_milli shares in
      let* state =
        post_transfer
          ~from_account:(Keeper_wallet trader_id)
          ~to_account:(Order_escrow order_id)
          ~amount_milli:max_notional
          ~memo:("escrow_bid:" ^ order_id)
          state
      in
      let sorted_asks = sort_asks resting_asks in
      let* rem_shares, rem_escrow, state, book, fills, surviving_asks =
        match_incoming_bid
          ~order_id
          ~corp_id
          ~buyer_id:trader_id
          ~limit_price:price_milli
          ~rem_shares:shares
          ~rem_escrow:max_notional
          ~state
          ~book
          ~fills_rev:[]
          ~kept_asks_rev:[]
          sorted_asks
      in
      let next_bids =
        if Z.equal rem_shares Z.zero
        then resting_bids
        else
          { order_id
          ; corp_id
          ; trader_id
          ; side = Bid
          ; price_milli
          ; remaining_shares = rem_shares
          ; escrowed_milli = rem_escrow
          ; placed_seq
          }
          :: resting_bids
      in
      let book = { book with orders = next_bids @ surviving_asks } in
      Ok ({ state with corps = String_map.add corp_id book state.corps }, fills)
    | Ask ->
      let* cap_table =
        remove_shares ~corp_id ~holder_id:trader_id shares book.cap_table
      in
      let book = { book with cap_table } in
      let sorted_bids = sort_bids resting_bids in
      let* rem_shares, state, book, fills, surviving_bids =
        match_incoming_ask
          ~order_id
          ~corp_id
          ~seller_id:trader_id
          ~limit_price:price_milli
          ~rem_shares:shares
          ~state
          ~book
          ~fills_rev:[]
          ~kept_bids_rev:[]
          sorted_bids
      in
      let next_asks =
        if Z.equal rem_shares Z.zero
        then resting_asks
        else
          { order_id
          ; corp_id
          ; trader_id
          ; side = Ask
          ; price_milli
          ; remaining_shares = rem_shares
          ; escrowed_milli = Z.zero
          ; placed_seq
          }
          :: resting_asks
      in
      let book = { book with orders = surviving_bids @ next_asks } in
      Ok ({ state with corps = String_map.add corp_id book state.corps }, fills))
;;

let find_order_across_corps order_id state =
  String_map.fold
    (fun corp_id book found ->
       match found with
       | Some _ -> found
       | None ->
         (match
            List.find_opt
              (fun (o : resting_order) -> String.equal o.order_id order_id)
              book.orders
          with
          | Some ord -> Some (corp_id, book, ord)
          | None -> None))
    state.corps
    None
;;

let cancel_order ~order_id state =
  match find_order_across_corps order_id state with
  | None -> Error (Unknown_order_id order_id)
  | Some (corp_id, book, ord) ->
    let remaining_orders =
      List.filter
        (fun (o : resting_order) -> not (String.equal o.order_id order_id))
        book.orders
    in
    (match ord.side with
     | Bid ->
       let* state =
         post_transfer
           ~from_account:(Order_escrow ord.order_id)
           ~to_account:(Keeper_wallet ord.trader_id)
           ~amount_milli:ord.escrowed_milli
           ~memo:("cancel_bid:" ^ ord.order_id)
           state
       in
       let book = { book with orders = remaining_orders } in
       Ok { state with corps = String_map.add corp_id book state.corps }
     | Ask ->
       let cap_table =
         add_shares ord.trader_id ord.remaining_shares book.cap_table
       in
       let book = { book with cap_table; orders = remaining_orders } in
       Ok { state with corps = String_map.add corp_id book state.corps })
;;

let beneficial_holdings (book : corp_book) =
  List.fold_left
    (fun acc (ord : resting_order) ->
       match ord.side with
       | Bid -> acc
       | Ask -> add_shares ord.trader_id ord.remaining_shares acc)
    book.cap_table
    book.orders
;;

let distribute_dividend ~corp_id ~total_milli ~memo state =
  let* () = check_positive "total_milli" total_milli in
  let* book = get_corp_book corp_id state in
  let treasury = Corp_treasury corp_id in
  let avail = raw_balance treasury state in
  if Z.compare avail total_milli < 0
  then
    Error
      (Insufficient_milli
         { account = treasury; required = total_milli; available = avail })
  else (
    let holdings = String_map.bindings (beneficial_holdings book) in
    let total_shares = book.meta.total_shares in
    let base_parts =
      List.map
        (fun (holder_id, shares) ->
           let quotient, remainder =
             Z.div_rem (Z.mul total_milli shares) total_shares
           in
           holder_id, shares, quotient, remainder)
        holdings
    in
    let base_sum =
      List.fold_left
        (fun acc (_id, _sh, q, _rem) -> Z.add acc q)
        Z.zero
        base_parts
    in
    let leftover = Z.to_int (Z.sub total_milli base_sum) in
    let ranked_for_extra =
      List.sort
        (fun (id_a, _sa, _qa, rem_a) (id_b, _sb, _qb, rem_b) ->
           match Z.compare rem_b rem_a with
           | 0 -> String.compare id_a id_b
           | ord -> ord)
        base_parts
    in
    let winners =
      ranked_for_extra
      |> List.filteri (fun idx _ -> idx < leftover)
      |> List.map (fun (id, _, _, _) -> id)
    in
    let payouts =
      List.map
        (fun (holder_id, shares_held, q, _rem) ->
           let paid_milli =
             if List.exists (String.equal holder_id) winners
             then Z.succ q
             else q
           in
           { holder_id; shares_held; paid_milli })
        base_parts
    in
    let* state =
      List.fold_left
        (fun st_res (p : dividend_payout) ->
           let* st = st_res in
           if Z.equal p.paid_milli Z.zero
           then Ok st
           else
             post_transfer
               ~from_account:treasury
               ~to_account:(Keeper_wallet p.holder_id)
               ~amount_milli:p.paid_milli
               ~memo
               st)
        (Ok state)
        payouts
    in
    Ok (state, payouts))
;;

let check_governance_quorum ~corp_id ~approving_holders ~quorum_bps state =
  if quorum_bps < 1 || quorum_bps > 10_000
  then Error (Invalid_quorum_bps quorum_bps)
  else (
    let* book = get_corp_book corp_id state in
    let holdings = beneficial_holdings book in
    let unique_approvers = List.sort_uniq String.compare approving_holders in
    let approved_shares =
      List.fold_left
        (fun acc holder_id ->
           match String_map.find_opt holder_id holdings with
           | Some s -> Z.add acc s
           | None -> acc)
        Z.zero
        unique_approvers
    in
    let approval_bps =
      Z.to_int
        (Z.div
           (Z.mul approved_shares (Z.of_int 10_000))
           book.meta.total_shares)
    in
    Ok (approval_bps >= quorum_bps, approval_bps))
;;

let wallet_balance_milli ~keeper_id state =
  raw_balance (Keeper_wallet keeper_id) state
;;

let treasury_balance_milli ~corp_id state =
  let* _book = get_corp_book corp_id state in
  Ok (raw_balance (Corp_treasury corp_id) state)
;;

let share_balance ~corp_id ~holder_id state =
  match String_map.find_opt corp_id state.corps with
  | None -> Z.zero
  | Some book ->
    (match String_map.find_opt holder_id book.cap_table with
     | Some s -> s
     | None -> Z.zero)
;;

let get_corporation ~corp_id state =
  let* book = get_corp_book corp_id state in
  Ok book.meta
;;

let wallet_escrowed_milli ~keeper_id state =
  String_map.fold
    (fun _ book total ->
      List.fold_left
        (fun total order ->
          if String.equal order.trader_id keeper_id then
            Z.add total order.escrowed_milli
          else total)
        total book.orders)
    state.corps Z.zero
;;

let resting_orders_for ~corp_id state =
  match String_map.find_opt corp_id state.corps with
  | None -> []
  | Some book -> book.orders
;;

let journal_entries state = List.rev state.journal_rev

let verify_trial_balance state =
  let net_sum, circulating =
    Account_map.fold
      (fun account bal (net, circ) ->
         let next_net = Z.add net bal in
         let next_circ =
           match account with
           | Central_mint -> circ
           | Keeper_wallet _ | Corp_treasury _ | Order_escrow _ -> Z.add circ bal
         in
         next_net, next_circ)
      state.balances
      (Z.zero, Z.zero)
  in
  if Z.equal net_sum Z.zero
  then Ok circulating
  else Error (Trial_balance_mismatch { net_sum })
;;

let journal_entry_to_yojson (e : journal_entry) =
  `Assoc
    [ "seq", `Int e.seq
    ; "debit", `String (account_id_to_string e.debit)
    ; "credit", `String (account_id_to_string e.credit)
    ; "amount_milli", `String (Z.to_string e.amount_milli)
    ; "memo", `String e.memo
    ]
;;

let trade_fill_to_yojson (f : trade_fill) =
  `Assoc
    [ "fill_seq", `Int f.fill_seq
    ; "corp_id", `String f.corp_id
    ; "maker_order_id", `String f.maker_order_id
    ; "taker_order_id", `String f.taker_order_id
    ; "buyer_id", `String f.buyer_id
    ; "seller_id", `String f.seller_id
    ; "shares", `String (Z.to_string f.shares)
    ; "price_milli", `String (Z.to_string f.price_milli)
    ]
;;

let resting_order_to_yojson (o : resting_order) =
  `Assoc
    [ "order_id", `String o.order_id
    ; "corp_id", `String o.corp_id
    ; "trader_id", `String o.trader_id
    ; "side", `String (order_side_to_string o.side)
    ; "price_milli", `String (Z.to_string o.price_milli)
    ; "remaining_shares", `String (Z.to_string o.remaining_shares)
    ; "escrowed_milli", `String (Z.to_string o.escrowed_milli)
    ; "placed_seq", `Int o.placed_seq
    ]
;;

let dividend_payout_to_yojson (p : dividend_payout) =
  `Assoc
    [ "holder_id", `String p.holder_id
    ; "shares_held", `String (Z.to_string p.shares_held)
    ; "paid_milli", `String (Z.to_string p.paid_milli)
    ]
;;

let corporation_to_yojson (corp : corporation) =
  let last_price_json =
    match corp.last_price_milli with
    | Some p -> `String (Z.to_string p)
    | None -> `Null
  in
  `Assoc
    [ "corp_id", `String corp.corp_id
    ; "charter_digest", `String corp.charter_digest
    ; "total_shares", `String (Z.to_string corp.total_shares)
    ; "last_price_milli", last_price_json
    ; "cumulative_volume_shares", `String (Z.to_string corp.cumulative_volume_shares)
    ]
;;
