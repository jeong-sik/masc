/**
 * @generated SignedSource<<3c33243b2be958b29d72d609a9372499>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type KeeperTurnOtherCauseKind = "APPROVAL" | "ASK_ANSWER" | "BOOTSTRAP" | "CHECK_RUN" | "KEEPER_ANSWER" | "NOT_RECORDED" | "PATCHBAY_EVENT" | "ROOM_MESSAGE" | "TOOL_RESULT" | "WORKSPACE_MESSAGE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type ConnectorFeed_turns$data = {
  readonly connectorTurns: {
    readonly edges: ReadonlyArray<{
      readonly node: {
        readonly cause: {
          readonly __typename: "KeeperTurnBoardCause";
          readonly post: {
            readonly title: string;
          } | null | undefined;
          readonly postId: string;
        } | {
          readonly __typename: "KeeperTurnOtherCause";
          readonly kind: KeeperTurnOtherCauseKind;
          readonly sender: string | null | undefined;
        } | {
          readonly __typename: "KeeperTurnScheduleCause";
          readonly scheduleId: string;
          readonly title: string | null | undefined;
        } | {
          readonly __typename: "KeeperTurnTaskCause";
          readonly task: {
            readonly title: string;
          } | null | undefined;
          readonly taskId: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly closedAt: number;
        readonly id: string;
        readonly keeperName: string;
        readonly subjects: ReadonlyArray<{
          readonly label: string;
          readonly opaque: boolean;
          readonly providerId: string;
          readonly reference: string;
          readonly url: string | null | undefined;
        }>;
        readonly " $fragmentSpreads": FragmentRefs<"ConnectorFeedPost_turn">;
      };
    }>;
    readonly hiddenKeepers: number;
    readonly pageInfo: {
      readonly endCursor: string | null | undefined;
      readonly hasNextPage: boolean;
    };
  };
  readonly " $fragmentType": "ConnectorFeed_turns";
};
export type ConnectorFeed_turns$key = {
  readonly " $data"?: ConnectorFeed_turns$data;
  readonly " $fragmentSpreads": FragmentRefs<"ConnectorFeed_turns">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v2 = [
  (v1/*:: as any*/)
];
return {
  "argumentDefinitions": [
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "after"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "before"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "first"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "keepers"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "last"
    }
  ],
  "kind": "Fragment",
  "metadata": {
    "connection": [
      {
        "count": null,
        "cursor": null,
        "direction": "bidirectional",
        "path": [
          "connectorTurns"
        ]
      }
    ]
  },
  "name": "ConnectorFeed_turns",
  "selections": [
    {
      "alias": "connectorTurns",
      "args": [
        {
          "kind": "Variable",
          "name": "keepers",
          "variableName": "keepers"
        }
      ],
      "concreteType": "ConnectorTurnsConnection",
      "kind": "LinkedField",
      "name": "__ConnectorFeed_connectorTurns_connection",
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
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "id",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "keeperName",
                  "storageKey": null
                },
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
                    (v0/*:: as any*/),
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
                        (v1/*:: as any*/)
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
                          "selections": (v2/*:: as any*/),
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
                          "selections": (v2/*:: as any*/),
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
                    {
                      "alias": null,
                      "args": null,
                      "kind": "ScalarField",
                      "name": "providerId",
                      "storageKey": null
                    },
                    {
                      "alias": null,
                      "args": null,
                      "kind": "ScalarField",
                      "name": "label",
                      "storageKey": null
                    },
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
                  "args": null,
                  "kind": "FragmentSpread",
                  "name": "ConnectorFeedPost_turn"
                },
                (v0/*:: as any*/)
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
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "hasPreviousPage",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "startCursor",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "hiddenKeepers",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Query",
  "abstractKey": null
};
})();

(node as any).hash = "c3df3874074be2955d6d81ce4564aa69";

export default node;
