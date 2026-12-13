type t =
  { total : int
  ; unreadable : Verification.unreadable_request list
  }

let read ~base_path =
  Result.map
    (fun (total, unreadable) -> { total; unreadable })
    (Verification_requests_page.summary_counts ~base_path)
;;
