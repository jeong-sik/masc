/**
 * @generated SignedSource<<88834baecac4324831c364d78e197c78>>
 * @relayHash 9b679841d5cce6a6610d9fe5c0c04923
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 94fb0e07fd793fc222a80607373b992ba59d9c75aaa01bf73d83bd137826bde2

import { ConcreteRequest } from 'relay-runtime';
export type GateConnectorBindingShape = "CHANNEL_ONLY" | "STANCED_TARGETS" | "%future added value";
export type GateConnectorConfigPhase = "DISABLED" | "ENABLED" | "INVALID" | "%future added value";
export type GateConnectorConnectionState = "CONNECTED" | "CONNECTED_UNAVAILABLE" | "DISCONNECTED" | "OFFLINE" | "STALE" | "%future added value";
export type GateConnectorCredentialSource = "ENV" | "FILE" | "NONE" | "%future added value";
export type GateConnectorDirectoryPhase = "COMPLETE" | "NOT_STARTED" | "PARTIAL" | "REFRESHING" | "%future added value";
export type GateConnectorGatewayState = "AWAITING_HELLO" | "CONNECTED" | "DISCONNECTED" | "FAILED" | "IDENTIFYING" | "RECONNECT_PENDING" | "RESUMING" | "%future added value";
export type GateConnectorImessagePollState = "DEGRADED" | "NOT_STARTED" | "POLLING" | "%future added value";
export type GateConnectorImessageReplyMode = "SELF_CHAT" | "SOURCE_CHAT" | "%future added value";
export type GateConnectorImessageSelfChatState = "ABSENT" | "KNOWN" | "NOT_LOOKED_UP" | "UNREADABLE" | "%future added value";
export type GateConnectorSlackAppPhase = "CLOSED" | "OPEN" | "REFUSED" | "VERIFYING" | "%future added value";
export type GateConnectorTargetKind = "CHANNEL" | "SERVER" | "%future added value";
export type GateConnectorUnmentioned = "IGNORE" | "PASSIVE" | "WAKE" | "%future added value";
export type GateConnectorsReadQuery$variables = Record<PropertyKey, never>;
export type GateConnectorsReadQuery$data = {
  readonly gateConnectors: ReadonlyArray<{
    readonly bindingShape: GateConnectorBindingShape | null | undefined;
    readonly bindings: {
      readonly __typename: "GateConnectorBindingsRead";
      readonly targets: ReadonlyArray<{
        readonly keeperName: string;
        readonly kind: GateConnectorTargetKind;
        readonly stance: {
          readonly trigger: string | null | undefined;
          readonly unmentioned: GateConnectorUnmentioned;
        } | null | undefined;
        readonly targetId: string;
      }>;
    } | {
      readonly __typename: "GateConnectorBindingsUnreadable";
      readonly reason: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    } | null | undefined;
    readonly botTokenPresent: boolean | null | undefined;
    readonly channel: string;
    readonly configState: {
      readonly reason: string | null | undefined;
      readonly state: GateConnectorConfigPhase;
    };
    readonly connection: GateConnectorConnectionState;
    readonly connectorId: string;
    readonly credentialSource: GateConnectorCredentialSource | null | undefined;
    readonly displayName: string;
    readonly enabled: boolean;
    readonly error: string | null | undefined;
    readonly gateway: {
      readonly botTokenPresent: boolean | null | undefined;
      readonly directory: {
        readonly authenticationFailed: ReadonlyArray<string>;
        readonly botUserName: string | null | undefined;
        readonly errors: ReadonlyArray<string>;
        readonly guildCount: number;
        readonly permissionDenied: ReadonlyArray<string>;
        readonly phase: GateConnectorDirectoryPhase;
      } | null | undefined;
      readonly enabled: boolean;
      readonly slackApps: {
        readonly apps: ReadonlyArray<{
          readonly botName: string | null | undefined;
          readonly botUserId: string | null | undefined;
          readonly connected: boolean;
          readonly error: string | null | undefined;
          readonly gatewayState: GateConnectorGatewayState;
          readonly grantedScopes: ReadonlyArray<string> | null | undefined;
          readonly keeperName: string;
          readonly phase: GateConnectorSlackAppPhase;
          readonly workspaceId: string | null | undefined;
          readonly workspaceName: string | null | undefined;
        }>;
        readonly folderError: string | null | undefined;
        readonly strayFiles: ReadonlyArray<string>;
      } | null | undefined;
      readonly state: GateConnectorGatewayState;
      readonly triggerPolicy: string;
    } | null | undefined;
    readonly imessage: {
      readonly chatDbReadable: boolean;
      readonly cursorRowid: number;
      readonly pollState: GateConnectorImessagePollState;
      readonly replyMode: GateConnectorImessageReplyMode;
      readonly selfChat: {
        readonly reason: string | null | undefined;
        readonly state: GateConnectorImessageSelfChatState;
      };
    } | null | undefined;
    readonly imessageConfig: {
      readonly chatDbPath: string;
      readonly cursorPath: string;
      readonly pollIntervalSec: number | null | undefined;
      readonly replyMode: string;
      readonly selfChatGuid: string;
      readonly selfChatGuidConfigured: boolean;
    } | null | undefined;
  }>;
};
export type GateConnectorsReadQuery = {
  response: GateConnectorsReadQuery$data;
  variables: GateConnectorsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "enabled",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v3 = [
  (v1/*:: as any*/),
  (v2/*:: as any*/)
],
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "error",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "botTokenPresent",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "phase",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "replyMode",
  "storageKey": null
},
v9 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "GateConnector",
    "kind": "LinkedField",
    "name": "gateConnectors",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "connectorId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "displayName",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "channel",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "connection",
        "storageKey": null
      },
      (v0/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "GateConnectorConfigState",
        "kind": "LinkedField",
        "name": "configState",
        "plural": false,
        "selections": (v3/*:: as any*/),
        "storageKey": null
      },
      (v4/*:: as any*/),
      (v5/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "credentialSource",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "bindingShape",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "bindings",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "__typename",
            "storageKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "GateConnectorTarget",
                "kind": "LinkedField",
                "name": "targets",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "kind",
                    "storageKey": null
                  },
                  {
                    "alias": "targetId",
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  },
                  (v6/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "GateConnectorStance",
                    "kind": "LinkedField",
                    "name": "stance",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "trigger",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "unmentioned",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "GateConnectorBindingsRead",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v2/*:: as any*/)
            ],
            "type": "GateConnectorBindingsUnreadable",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "GateConnectorGateway",
        "kind": "LinkedField",
        "name": "gateway",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          (v5/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "triggerPolicy",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "GateConnectorDirectory",
            "kind": "LinkedField",
            "name": "directory",
            "plural": false,
            "selections": [
              (v7/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "botUserName",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "guildCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "authenticationFailed",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "permissionDenied",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "errors",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "GateConnectorSlackApps",
            "kind": "LinkedField",
            "name": "slackApps",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "GateConnectorSlackApp",
                "kind": "LinkedField",
                "name": "apps",
                "plural": true,
                "selections": [
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "connected",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "gatewayState",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "botUserId",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "botName",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "workspaceId",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "workspaceName",
                    "storageKey": null
                  },
                  (v4/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "grantedScopes",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "strayFiles",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "folderError",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "GateConnectorImessageConfig",
        "kind": "LinkedField",
        "name": "imessageConfig",
        "plural": false,
        "selections": [
          (v8/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "pollIntervalSec",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "chatDbPath",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "selfChatGuid",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "selfChatGuidConfigured",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cursorPath",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "GateConnectorImessageStatus",
        "kind": "LinkedField",
        "name": "imessage",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "pollState",
            "storageKey": null
          },
          (v8/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "GateConnectorImessageSelfChat",
            "kind": "LinkedField",
            "name": "selfChat",
            "plural": false,
            "selections": (v3/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cursorRowid",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "chatDbReadable",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "GateConnectorsReadQuery",
    "selections": (v9/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "GateConnectorsReadQuery",
    "selections": (v9/*:: as any*/)
  },
  "params": {
    "cacheID": "9b679841d5cce6a6610d9fe5c0c04923",
    "id": "94fb0e07fd793fc222a80607373b992ba59d9c75aaa01bf73d83bd137826bde2",
    "metadata": {},
    "name": "GateConnectorsReadQuery",
    "operationKind": "query",
    "text": "query GateConnectorsReadQuery {\n  gateConnectors {\n    connectorId\n    displayName\n    channel\n    connection\n    enabled\n    configState {\n      state\n      reason\n    }\n    error\n    botTokenPresent\n    credentialSource\n    bindingShape\n    bindings {\n      __typename\n      ... on GateConnectorBindingsRead {\n        targets {\n          kind\n          targetId: id\n          keeperName\n          stance {\n            trigger\n            unmentioned\n          }\n        }\n      }\n      ... on GateConnectorBindingsUnreadable {\n        reason\n      }\n    }\n    gateway {\n      enabled\n      state\n      botTokenPresent\n      triggerPolicy\n      directory {\n        phase\n        botUserName\n        guildCount\n        authenticationFailed\n        permissionDenied\n        errors\n      }\n      slackApps {\n        apps {\n          keeperName\n          phase\n          connected\n          gatewayState\n          botUserId\n          botName\n          workspaceId\n          workspaceName\n          error\n          grantedScopes\n        }\n        strayFiles\n        folderError\n      }\n    }\n    imessageConfig {\n      replyMode\n      pollIntervalSec\n      chatDbPath\n      selfChatGuid\n      selfChatGuidConfigured\n      cursorPath\n    }\n    imessage {\n      pollState\n      replyMode\n      selfChat {\n        state\n        reason\n      }\n      cursorRowid\n      chatDbReadable\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "7dda7cdcdac48d5917d064c38239eefc";

export default node;
