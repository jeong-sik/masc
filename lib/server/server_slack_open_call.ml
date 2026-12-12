let until_settled ~what ~sleep ~call =
  let rec attempt number =
    match call () with
    | Ok _ as settled -> settled
    | Error error ->
      let error = Slack_app.call_error_of_rest error in
      if Slack_app.retryable error then begin
        let delay_ms = Slack_gateway_state.next_backoff_ms number in
        Log.Server.warn "Slack %s failed (%s); trying again in %d ms" what
          (Slack_app.call_error_to_string error) delay_ms;
        sleep (float_of_int delay_ms /. 1000.0);
        attempt (number + 1)
      end
      else Error error
  in
  attempt 0
