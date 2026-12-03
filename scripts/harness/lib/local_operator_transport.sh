#!/usr/bin/env bash

# Keep local operator requests on a direct connection to their server.
harness_operator_curl() {
  curl --disable --noproxy '*' --max-redirs 0 "$@"
}
