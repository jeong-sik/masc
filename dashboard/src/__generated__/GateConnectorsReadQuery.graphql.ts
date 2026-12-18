/**
 * @generated SignedSource<<c491e44ebe7e0a7e87ac242423f3413d>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type GateConnectorBindingShape = "CHANNEL_AND_DIRECT_MESSAGES" | "CHANNEL_ONLY" | "STANCED_TARGETS" | "%future added value";
export type GateConnectorConfigPhase = "DISABLED" | "ENABLED" | "INVALID" | "%future added value";
export type GateConnectorConnection = "CONNECTED" | "CONNECTED_UNAVAILABLE" | "DISCONNECTED" | "OFFLINE" | "STALE" | "%future added value";
export type GateConnectorCredentialSource = "ENV" | "FILE" | "NONE" | "%future added value";
export type GateConnectorDirectoryPhase = "COMPLETE" | "NOT_STARTED" | "PARTIAL" | "REFRESHING" | "%future added value";
export type GateConnectorGatewayState = "AWAITING_HELLO" | "CONNECTED" | "DISCONNECTED" | "FAILED" | "IDENTIFYING" | "RECONNECT_PENDING" | "RESUMING" | "%future added value";
export type GateConnectorImessagePollState = "DEGRADED" | "NOT_STARTED" | "POLLING" | "%future added value";
export type GateConnectorImessageReplyMode = "SELF_CHAT" | "SOURCE_CHAT" | "%future added value";
export type GateConnectorSlackAppKind = "KEEPER" | "SHARED" | "%future added value";
export type GateConnectorSlackAppPhase = "CLOSED" | "NOT_CONFIGURED" | "OPEN" | "REFUSED" | "ROWS_REMAIN" | "VERIFYING" | "%future added value";
export type GateConnectorTargetKind = "CHANNEL" | "DIRECT_MESSAGES" | "SERVER" | "%future added value";
export type GateConnectorUnmentioned = "IGNORE" | "PASSIVE" | "WAKE" | "%future added value";
export type GateConnectorsReadQuery$variables = Record<PropertyKey, never>;
export type GateConnectorsReadQuery$data = {
  readonly gateConnectors: ReadonlyArray<{
    readonly bindingShape: GateConnectorBindingShape;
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
    };
    readonly botTokenPresent: boolean | null | undefined;
    readonly channel: string;
    readonly configState: {
      readonly reason: string | null | undefined;
      readonly state: GateConnectorConfigPhase;
    };
    readonly connected: boolean;
    readonly connection: GateConnectorConnection;
    readonly connectorId: string;
    readonly credentialSource: GateConnectorCredentialSource | null | undefined;
    readonly directMessages: {
      readonly rows: {
        readonly __typename: "GateConnectorDirectMessagesRead";
        readonly rows: ReadonlyArray<{
          readonly keeperName: string;
          readonly teamId: string;
        }>;
      } | {
        readonly __typename: "GateConnectorDirectMessagesUnreadable";
        readonly reason: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly workspaceId: string | null | undefined;
    } | null | undefined;
    readonly displayName: string;
    readonly enabled: boolean;
    readonly error: string | null | undefined;
    readonly gateway: {
      readonly appTokenPresent: boolean | null | undefined;
      readonly botTokenPresent: boolean;
      readonly directory: {
        readonly authenticationFailed: ReadonlyArray<string>;
        readonly botUserName: string | null | undefined;
        readonly errors: ReadonlyArray<string>;
        readonly guildCount: number;
        readonly permissionDenied: ReadonlyArray<string>;
        readonly phase: GateConnectorDirectoryPhase;
      } | null | undefined;
      readonly enabled: boolean;
      readonly lastReadyAt: string | null | undefined;
      readonly slackApps: {
        readonly apps: ReadonlyArray<{
          readonly botName: string | null | undefined;
          readonly botUserId: string | null | undefined;
          readonly connected: boolean;
          readonly error: string | null | undefined;
          readonly gatewayState: GateConnectorGatewayState;
          readonly grantedScopes: ReadonlyArray<string> | null | undefined;
          readonly keeperName: string | null | undefined;
          readonly kind: GateConnectorSlackAppKind;
          readonly phase: GateConnectorSlackAppPhase;
          readonly remainingChannels: ReadonlyArray<string>;
          readonly remainingDirectMessages: ReadonlyArray<string>;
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
      readonly selfChatGuid: string;
    } | null | undefined;
    readonly imessageConfig: {
      readonly chatDbPath: string;
      readonly cursorPath: string;
      readonly pollIntervalSec: number;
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
  "name": "connected",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "enabled",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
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
  "name": "__typename",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v9 = [
  (v3/*:: as any*/)
],
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "workspaceId",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "phase",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "replyMode",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "selfChatGuid",
  "storageKey": null
},
v14 = [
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
      (v1/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "GateConnectorConfigState",
        "kind": "LinkedField",
        "name": "configState",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/)
        ],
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
          (v6/*:: as any*/),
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
                  (v7/*:: as any*/),
                  {
                    "alias": "targetId",
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  },
                  (v8/*:: as any*/),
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
            "selections": (v9/*:: as any*/),
            "type": "GateConnectorBindingsUnreadable",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "GateConnectorDirectMessages",
        "kind": "LinkedField",
        "name": "directMessages",
        "plural": false,
        "selections": [
          (v10/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "rows",
            "plural": false,
            "selections": [
              (v6/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "GateConnectorDirectMessagesRow",
                    "kind": "LinkedField",
                    "name": "rows",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "teamId",
                        "storageKey": null
                      },
                      (v8/*:: as any*/)
                    ],
                    "storageKey": null
                  }
                ],
                "type": "GateConnectorDirectMessagesRead",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": (v9/*:: as any*/),
                "type": "GateConnectorDirectMessagesUnreadable",
                "abstractKey": null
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
        "concreteType": "GateConnectorGateway",
        "kind": "LinkedField",
        "name": "gateway",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v5/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "appTokenPresent",
            "storageKey": null
          },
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
            "kind": "ScalarField",
            "name": "lastReadyAt",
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
              (v11/*:: as any*/),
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
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v11/*:: as any*/),
                  (v0/*:: as any*/),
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
                  (v10/*:: as any*/),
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
                    "name": "remainingChannels",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "remainingDirectMessages",
                    "storageKey": null
                  },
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
          (v12/*:: as any*/),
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
          (v13/*:: as any*/),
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
          (v12/*:: as any*/),
          (v13/*:: as any*/),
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
    "selections": (v14/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "GateConnectorsReadQuery",
    "selections": (v14/*:: as any*/)
  },
  "params": {
    "cacheID": "63804818a91b7efdd2d2c80ab71f690b",
    "id": null,
    "metadata": {},
    "name": "GateConnectorsReadQuery",
    "operationKind": "query",
    "text": "query GateConnectorsReadQuery {\n  gateConnectors {\n    connectorId\n    displayName\n    channel\n    connection\n    connected\n    enabled\n    configState {\n      state\n      reason\n    }\n    error\n    botTokenPresent\n    credentialSource\n    bindingShape\n    bindings {\n      __typename\n      ... on GateConnectorBindingsRead {\n        targets {\n          kind\n          targetId: id\n          keeperName\n          stance {\n            trigger\n            unmentioned\n          }\n        }\n      }\n      ... on GateConnectorBindingsUnreadable {\n        reason\n      }\n    }\n    directMessages {\n      workspaceId\n      rows {\n        __typename\n        ... on GateConnectorDirectMessagesRead {\n          rows {\n            teamId\n            keeperName\n          }\n        }\n        ... on GateConnectorDirectMessagesUnreadable {\n          reason\n        }\n      }\n    }\n    gateway {\n      enabled\n      state\n      botTokenPresent\n      appTokenPresent\n      triggerPolicy\n      lastReadyAt\n      directory {\n        phase\n        botUserName\n        guildCount\n        authenticationFailed\n        permissionDenied\n        errors\n      }\n      slackApps {\n        apps {\n          kind\n          keeperName\n          phase\n          connected\n          gatewayState\n          botUserId\n          botName\n          workspaceId\n          workspaceName\n          error\n          remainingChannels\n          remainingDirectMessages\n          grantedScopes\n        }\n        strayFiles\n        folderError\n      }\n    }\n    imessageConfig {\n      replyMode\n      pollIntervalSec\n      chatDbPath\n      selfChatGuid\n      selfChatGuidConfigured\n      cursorPath\n    }\n    imessage {\n      pollState\n      replyMode\n      selfChatGuid\n      cursorRowid\n      chatDbReadable\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "313caf5af6b361f62ed1127adefef4b6";

export default node;
