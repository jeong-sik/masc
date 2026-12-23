/**
 * @generated SignedSource<<7433a6171458d8443b79d23e563b5bea>>
 * @relayHash 9e2077eb218fda037ef9797ca6654d4b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 319d39c3efef76f22046f9c8e761244b002e11443ab8e99f6228efddb43bdf9c

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ConnectorFeedReadQuery$variables = {
  after?: string | null | undefined;
  first: number;
  keepers?: ReadonlyArray<string> | null | undefined;
};
export type ConnectorFeedReadQuery$data = {
  readonly connectorTurns: {
    readonly unread: ReadonlyArray<{
      readonly detail: string;
      readonly keeperName: string;
    }>;
  };
  readonly " $fragmentSpreads": FragmentRefs<"ConnectorFeed_turns">;
};
export type ConnectorFeedReadQuery = {
  response: ConnectorFeedReadQuery$data;
  variables: ConnectorFeedReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "after"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "first"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keepers"
},
v3 = [
  {
    "kind": "Variable",
    "name": "after",
    "variableName": "after"
  },
  {
    "kind": "Variable",
    "name": "first",
    "variableName": "first"
  },
  {
    "kind": "Variable",
    "name": "keepers",
    "variableName": "keepers"
  }
],
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "concreteType": "ConnectorTurnsUnread",
  "kind": "LinkedField",
  "name": "unread",
  "plural": true,
  "selections": [
    (v4/*:: as any*/),
    (v5/*:: as any*/)
  ],
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v10 = [
  (v9/*:: as any*/),
  (v7/*:: as any*/)
],
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "providerId",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "label",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "ConnectorFeedReadQuery",
    "selections": [
      {
        "args": (v3/*:: as any*/),
        "kind": "FragmentSpread",
        "name": "ConnectorFeed_turns"
      },
      {
        "alias": null,
        "args": (v3/*:: as any*/),
        "concreteType": "ConnectorTurnsConnection",
        "kind": "LinkedField",
        "name": "connectorTurns",
        "plural": false,
        "selections": [
          (v6/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "ConnectorFeedReadQuery",
    "selections": [
      {
        "alias": null,
        "args": (v3/*:: as any*/),
        "concreteType": "ConnectorTurnsConnection",
        "kind": "LinkedField",
        "name": "connectorTurns",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "ConnectorTurnsEdge",
            "kind": "LinkedField",
            "name": "edges",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperTurn",
                "kind": "LinkedField",
                "name": "node",
                "plural": false,
                "selections": [
                  (v7/*:: as any*/),
                  (v4/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "closedAt",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "cause",
                    "plural": false,
                    "selections": [
                      (v8/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "scheduleId",
                            "storageKey": null
                          },
                          (v9/*:: as any*/)
                        ],
                        "type": "KeeperTurnScheduleCause",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "taskId",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "concreteType": "Task",
                            "kind": "LinkedField",
                            "name": "task",
                            "plural": false,
                            "selections": (v10/*:: as any*/),
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperTurnTaskCause",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "postId",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "concreteType": "BoardPost",
                            "kind": "LinkedField",
                            "name": "post",
                            "plural": false,
                            "selections": (v10/*:: as any*/),
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperTurnBoardCause",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "kind",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "sender",
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperTurnOtherCause",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperTurnSubject",
                    "kind": "LinkedField",
                    "name": "subjects",
                    "plural": true,
                    "selections": [
                      (v11/*:: as any*/),
                      (v12/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "reference",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "opaque",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "url",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "turnRef",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "openedAt",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "callsUntil",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "outcome",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperTurnService",
                    "kind": "LinkedField",
                    "name": "services",
                    "plural": true,
                    "selections": [
                      (v11/*:: as any*/),
                      (v12/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "calls",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "failed",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "held",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "closing",
                    "plural": false,
                    "selections": [
                      (v8/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "text",
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperTurnClosingText",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "reason",
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperTurnClosingAbsent",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          (v5/*:: as any*/)
                        ],
                        "type": "KeeperTurnClosingUnavailable",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  (v8/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cursor",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PageInfo",
            "kind": "LinkedField",
            "name": "pageInfo",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "endCursor",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "hasNextPage",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "lookedBackTo",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "hiddenKeepers",
            "storageKey": null
          },
          (v6/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": (v3/*:: as any*/),
        "filters": [
          "keepers"
        ],
        "handle": "connection",
        "key": "ConnectorFeed_connectorTurns",
        "kind": "LinkedHandle",
        "name": "connectorTurns"
      }
    ]
  },
  "params": {
    "cacheID": "9e2077eb218fda037ef9797ca6654d4b",
    "id": "319d39c3efef76f22046f9c8e761244b002e11443ab8e99f6228efddb43bdf9c",
    "metadata": {},
    "name": "ConnectorFeedReadQuery",
    "operationKind": "query",
    "text": "query ConnectorFeedReadQuery(\n  $first: Int!\n  $after: String\n  $keepers: [String!]\n) {\n  ...ConnectorFeed_turns_2bvA5N\n  connectorTurns(first: $first, after: $after, keepers: $keepers) {\n    unread {\n      keeperName\n      detail\n    }\n  }\n}\n\nfragment ConnectorFeedPost_turn on KeeperTurn {\n  keeperName\n  turnRef\n  openedAt\n  closedAt\n  callsUntil\n  outcome\n  services {\n    providerId\n    label\n    calls\n    failed\n    held\n  }\n  closing {\n    __typename\n    ... on KeeperTurnClosingText {\n      text\n    }\n    ... on KeeperTurnClosingAbsent {\n      reason\n    }\n    ... on KeeperTurnClosingUnavailable {\n      detail\n    }\n  }\n}\n\nfragment ConnectorFeed_turns_2bvA5N on Query {\n  connectorTurns(first: $first, after: $after, keepers: $keepers) {\n    edges {\n      node {\n        id\n        keeperName\n        closedAt\n        cause {\n          __typename\n          ... on KeeperTurnScheduleCause {\n            scheduleId\n            title\n          }\n          ... on KeeperTurnTaskCause {\n            taskId\n            task {\n              title\n              id\n            }\n          }\n          ... on KeeperTurnBoardCause {\n            postId\n            post {\n              title\n              id\n            }\n          }\n          ... on KeeperTurnOtherCause {\n            kind\n            sender\n          }\n        }\n        subjects {\n          providerId\n          label\n          reference\n          opaque\n          url\n        }\n        ...ConnectorFeedPost_turn\n        __typename\n      }\n      cursor\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n    lookedBackTo\n    hiddenKeepers\n  }\n}\n"
  }
};
})();

(node as any).hash = "1dadeed5c536442cd6850d17ed630cde";

export default node;
