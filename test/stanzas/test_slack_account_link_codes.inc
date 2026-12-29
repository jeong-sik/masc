; One-time link codes for Slack accounts that wrote to a Keeper app: what a
; live code shows, a look that leaves it live, a redeem that ends it, the
; ten minutes, and one live code per account. Guest codes are kept in a file
; of a temporary workspace and outlive the server that issued them. Every
; instant is given. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_slack_account_link_codes)
 (modules test_slack_account_link_codes)
 (libraries masc.auth masc.fs_compat alcotest ptime))
