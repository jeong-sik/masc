/**
 * @generated SignedSource<<a9cf71ee912618dd1feab6c3e5cf97ac>>
 * @relayHash c9848cadac5c03537d186fe0f4b523fb
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID bc40c7f4fb6702744e8b909d4ed2fbb94f6a8d36477087ff3621164b914ea2a1

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type AddBoardCommentInput = {
  attachmentIds?: ReadonlyArray<string> | null | undefined;
  content: string;
  parentId?: string | null | undefined;
  postId: string;
};
export type BoardCommentWriteMutation$variables = {
  connections: ReadonlyArray<string>;
  input: AddBoardCommentInput;
};
export type BoardCommentWriteMutation$data = {
  readonly addBoardComment: {
    readonly __typename: "BoardCommentAdded";
    readonly comment: {
      readonly commentId: string;
      readonly content: string;
      readonly createdAt: number;
      readonly id: string;
      readonly parent: {
        readonly id: string;
      } | null | undefined;
      readonly post: {
        readonly id: string;
        readonly replyCount: number;
      } | null | undefined;
      readonly " $fragmentSpreads": FragmentRefs<"BoardAuthorKarma_entry" | "BoardComment_comment">;
    };
  } | {
    readonly __typename: "BoardWriteFailed";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type BoardCommentWriteMutation = {
  response: BoardCommentWriteMutation$data;
  variables: BoardCommentWriteMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "connections"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "input"
},
v2 = [
  {
    "kind": "Variable",
    "name": "input",
    "variableName": "input"
  }
],
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "commentId",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "content",
  "storageKey": null
},
v7 = [
  (v4/*:: as any*/)
],
v8 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardComment",
  "kind": "LinkedField",
  "name": "parent",
  "plural": false,
  "selections": (v7/*:: as any*/),
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardPost",
  "kind": "LinkedField",
  "name": "post",
  "plural": false,
  "selections": [
    (v4/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "replyCount",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "authorKarma",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "unreadableKarmaSources",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v14 = {
  "kind": "InlineFragment",
  "selections": [
    (v13/*:: as any*/)
  ],
  "type": "BoardWriteFailed",
  "abstractKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "attachmentId",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardCommentWriteMutation",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "addBoardComment",
        "plural": false,
        "selections": [
          (v3/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardComment",
                "kind": "LinkedField",
                "name": "comment",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "BoardAuthorKarma_entry",
                    "selections": [
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          (v11/*:: as any*/),
                          (v12/*:: as any*/)
                        ],
                        "type": "BoardEntry",
                        "abstractKey": "__isBoardEntry"
                      }
                    ],
                    "args": null,
                    "argumentDefinitions": []
                  },
                  {
                    "args": null,
                    "kind": "FragmentSpread",
                    "name": "BoardComment_comment"
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "BoardCommentAdded",
            "abstractKey": null
          },
          (v14/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "BoardCommentWriteMutation",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "addBoardComment",
        "plural": false,
        "selections": [
          (v3/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardComment",
                "kind": "LinkedField",
                "name": "comment",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "author",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "createdAtIso",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "audience",
                    "plural": false,
                    "selections": [
                      (v3/*:: as any*/),
                      {
                        "kind": "TypeDiscriminator",
                        "abstractKey": "__isBoardAudience"
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "targets",
                            "storageKey": null
                          }
                        ],
                        "type": "BoardAudienceTargets",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "broadcast",
                            "storageKey": null
                          }
                        ],
                        "type": "BoardAudienceBroadcast",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "attachments",
                    "plural": true,
                    "selections": [
                      (v3/*:: as any*/),
                      {
                        "kind": "TypeDiscriminator",
                        "abstractKey": "__isAttachmentResult"
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          (v15/*:: as any*/),
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "sha256",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "url",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "mimeType",
                            "storageKey": null
                          },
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
                            "name": "bytes",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "width",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "height",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "filename",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "origin",
                            "storageKey": null
                          }
                        ],
                        "type": "Attachment",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          (v15/*:: as any*/),
                          (v13/*:: as any*/)
                        ],
                        "type": "AttachmentUnavailable",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v7/*:: as any*/),
                        "type": "Node",
                        "abstractKey": "__isNode"
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v11/*:: as any*/),
                      (v12/*:: as any*/),
                      (v3/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "BoardReactionSummary",
                        "kind": "LinkedField",
                        "name": "reactions",
                        "plural": true,
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "emoji",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "count",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "reacted",
                            "storageKey": null
                          }
                        ],
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "supportedReactionEmojis",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "votes",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "currentVote",
                        "storageKey": null
                      }
                    ],
                    "type": "BoardEntry",
                    "abstractKey": "__isBoardEntry"
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "filters": null,
                "handle": "appendNode",
                "key": "",
                "kind": "LinkedHandle",
                "name": "comment",
                "handleArgs": [
                  {
                    "kind": "Variable",
                    "name": "connections",
                    "variableName": "connections"
                  },
                  {
                    "kind": "Literal",
                    "name": "edgeTypeName",
                    "value": "BoardCommentEdge"
                  }
                ]
              }
            ],
            "type": "BoardCommentAdded",
            "abstractKey": null
          },
          (v14/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "c9848cadac5c03537d186fe0f4b523fb",
    "id": "bc40c7f4fb6702744e8b909d4ed2fbb94f6a8d36477087ff3621164b914ea2a1",
    "metadata": {},
    "name": "BoardCommentWriteMutation",
    "operationKind": "mutation",
    "text": "mutation BoardCommentWriteMutation(\n  $input: AddBoardCommentInput!\n) {\n  addBoardComment(input: $input) {\n    __typename\n    ... on BoardCommentAdded {\n      comment {\n        id\n        commentId\n        content\n        parent {\n          id\n        }\n        createdAt\n        post {\n          id\n          replyCount\n        }\n        ...BoardAuthorKarma_entry\n        ...BoardComment_comment\n      }\n    }\n    ... on BoardWriteFailed {\n      detail\n    }\n  }\n}\n\nfragment AttachmentNodes_attachments on AttachmentResult {\n  __isAttachmentResult: __typename\n  __typename\n  ... on Attachment {\n    attachmentId\n    sha256\n    url\n    mimeType\n    kind\n    bytes\n    width\n    height\n    filename\n    origin\n  }\n  ... on AttachmentUnavailable {\n    attachmentId\n    detail\n  }\n}\n\nfragment BoardAudience_audience on BoardAudience {\n  __isBoardAudience: __typename\n  __typename\n  ... on BoardAudienceTargets {\n    targets\n  }\n  ... on BoardAudienceBroadcast {\n    broadcast\n  }\n}\n\nfragment BoardAuthorKarma_entry on BoardEntry {\n  __isBoardEntry: __typename\n  authorKarma\n  unreadableKarmaSources\n}\n\nfragment BoardComment_comment on BoardComment {\n  id\n  commentId\n  parent {\n    id\n  }\n  author\n  content\n  createdAtIso\n  audience {\n    __typename\n    ...BoardAudience_audience\n  }\n  attachments {\n    __typename\n    ...AttachmentNodes_attachments\n    ... on Node {\n      __isNode: __typename\n      id\n    }\n  }\n  ...BoardReactions_entry\n  ...BoardVotes_entry\n}\n\nfragment BoardReactions_entry on BoardEntry {\n  __isBoardEntry: __typename\n  __typename\n  id\n  reactions {\n    emoji\n    count\n    reacted\n  }\n  supportedReactionEmojis\n}\n\nfragment BoardVotes_entry on BoardEntry {\n  __isBoardEntry: __typename\n  __typename\n  id\n  votes\n  currentVote\n}\n"
  }
};
})();

(node as any).hash = "ad210c5f6add626667576d798875cf37";

export default node;
