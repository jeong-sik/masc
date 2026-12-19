let until_settled ~what ~waits ~sleep ~call =
  let rec attempt number =
    match call () with
    | Ok _ as settled -> settled
    | Error error ->
      let error = Slack_app.call_error_of_rest error in
      if Slack_app.retryable error then begin
        let delay_sec = Slack_gateway_state.next_wait_sec waits number in
        Log.Server.warn "Slack %s failed (%s); trying again in %.3f s" what
          (Slack_app.call_error_to_string error) delay_sec;
        sleep delay_sec;
        attempt (number + 1)
      end
      else Error error
  in
  attempt 0
