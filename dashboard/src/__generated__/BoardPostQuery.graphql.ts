/**
 * @generated SignedSource<<09d805fef9e6e63c8b450ee38993f198>>
 * @relayHash 42d9c60e54cc2e92a1aa783a7c9dc69a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1a59e16d2484486070dced9d17815e5c54873a9e942223a89feedfe4c771b329

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardPostQuery$variables = {
  commentId: string;
  count: number;
  linked: boolean;
  postId: string;
};
export type BoardPostQuery$data = {
  readonly boardPost: {
    readonly __typename: "BoardPost";
    readonly author: string;
    readonly comment?: {
      readonly " $fragmentSpreads": FragmentRefs<"BoardComments_focus">;
    } | null | undefined;
    readonly post: {
      readonly " $fragmentSpreads": FragmentRefs<"BoardPost_post">;
    } | null | undefined;
  } | {
    readonly __typename: "BoardPostNotFound";
    readonly postId: string;
  } | {
    readonly __typename: "BoardPostUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type BoardPostQuery = {
  response: BoardPostQuery$data;
  variables: BoardPostQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "commentId"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "count"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "linked"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "postId"
},
v4 = [
  {
    "kind": "Variable",
    "name": "id",
    "variableName": "postId"
  }
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "author",
  "storageKey": null
},
v7 = [
  {
    "kind": "Variable",
    "name": "id",
    "variableName": "commentId"
  }
],
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
},
v9 = {
  "kind": "InlineFragment",
  "selections": [
    (v8/*:: as any*/)
  ],
  "type": "BoardPostNotFound",
  "abstractKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v11 = {
  "kind": "InlineFragment",
  "selections": [
    (v10/*:: as any*/)
  ],
  "type": "BoardPostUnavailable",
  "abstractKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "summary",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "attachmentId",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sha256",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "url",
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v19 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bytes",
  "storageKey": null
},
v20 = [
  (v12/*:: as any*/)
],
v21 = {
  "kind": "InlineFragment",
  "selections": (v20/*:: as any*/),
  "type": "Node",
  "abstractKey": "__isNode"
},
v22 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "attachments",
  "plural": true,
  "selections": [
    (v5/*:: as any*/),
    {
      "kind": "TypeDiscriminator",
      "abstractKey": "__isAttachmentResult"
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v15/*:: as any*/),
        (v16/*:: as any*/),
        (v17/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "mimeType",
          "storageKey": null
        },
        (v18/*:: as any*/),
        (v19/*:: as any*/),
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
        (v10/*:: as any*/)
      ],
      "type": "AttachmentUnavailable",
      "abstractKey": null
    },
    (v21/*:: as any*/)
  ],
  "storageKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "visibility",
  "storageKey": null
},
v25 = [
  {
    "kind": "Variable",
    "name": "first",
    "variableName": "count"
  }
],
v26 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v27 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "commentId",
  "storageKey": null
},
v28 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardComment",
  "kind": "LinkedField",
  "name": "parent",
  "plural": false,
  "selections": (v20/*:: as any*/),
  "storageKey": null
},
v29 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "content",
  "storageKey": null
},
v30 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAtIso",
  "storageKey": null
},
v31 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "audience",
  "plural": false,
  "selections": [
    (v5/*:: as any*/),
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
v32 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "authorKarma",
  "storageKey": null
},
v33 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "unreadableKarmaSources",
  "storageKey": null
},
v34 = {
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
v35 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "supportedReactionEmojis",
  "storageKey": null
},
v36 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "votes",
  "storageKey": null
},
v37 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "currentVote",
  "storageKey": null
},
v38 = {
  "kind": "InlineFragment",
  "selections": [
    (v32/*:: as any*/),
    (v33/*:: as any*/),
    (v34/*:: as any*/),
    (v35/*:: as any*/),
    (v36/*:: as any*/),
    (v37/*:: as any*/)
  ],
  "type": "BoardEntry",
  "abstractKey": "__isBoardEntry"
},
v39 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "hearth",
  "storageKey": null
},
v40 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pinned",
  "storageKey": null
},
v41 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAtIso",
  "storageKey": null
},
v42 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardPostOrigin",
  "kind": "LinkedField",
  "name": "origin",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "turnRef",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v43 = {
  "kind": "InlineFragment",
  "selections": [
    (v32/*:: as any*/),
    (v33/*:: as any*/),
    (v5/*:: as any*/),
    (v34/*:: as any*/),
    (v35/*:: as any*/),
    (v36/*:: as any*/),
    (v37/*:: as any*/)
  ],
  "type": "BoardEntry",
  "abstractKey": "__isBoardEntry"
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardPostQuery",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "boardPost",
        "plural": false,
        "selections": [
          (v5/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v6/*:: as any*/),
              {
                "fragment": {
                  "kind": "InlineFragment",
                  "selections": [
                    {
                      "args": [
                        {
                          "kind": "Variable",
                          "name": "count",
                          "variableName": "count"
                        }
                      ],
                      "kind": "FragmentSpread",
                      "name": "BoardPost_post"
                    }
                  ],
                  "type": "BoardPost",
                  "abstractKey": null
                },
                "kind": "AliasedInlineFragmentSpread",
                "name": "post"
              },
              {
                "condition": "linked",
                "kind": "Condition",
                "passingValue": true,
                "selections": [
                  {
                    "alias": null,
                    "args": (v7/*:: as any*/),
                    "concreteType": "BoardComment",
                    "kind": "LinkedField",
                    "name": "comment",
                    "plural": false,
                    "selections": [
                      {
                        "args": null,
                        "kind": "FragmentSpread",
                        "name": "BoardComments_focus"
                      }
                    ],
                    "storageKey": null
                  }
                ]
              }
            ],
            "type": "BoardPost",
            "abstractKey": null
          },
          (v9/*:: as any*/),
          (v11/*:: as any*/)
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
      (v3/*:: as any*/),
      (v0/*:: as any*/),
      (v2/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "BoardPostQuery",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "boardPost",
        "plural": false,
        "selections": [
          (v5/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v6/*:: as any*/),
              (v12/*:: as any*/),
              (v8/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "authorRevision",
                "storageKey": null
              },
              (v13/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "body",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardPostCloseState",
                "kind": "LinkedField",
                "name": "closed",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "closedBy",
                    "storageKey": null
                  },
                  (v14/*:: as any*/)
                ],
                "storageKey": null
              },
              (v22/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "media",
                "plural": true,
                "selections": [
                  (v5/*:: as any*/),
                  {
                    "kind": "TypeDiscriminator",
                    "abstractKey": "__isBoardPostMedia"
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v18/*:: as any*/),
                      (v23/*:: as any*/),
                      (v16/*:: as any*/),
                      (v19/*:: as any*/)
                    ],
                    "type": "BoardPostMediaArtifact",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v18/*:: as any*/),
                      (v23/*:: as any*/),
                      (v17/*:: as any*/)
                    ],
                    "type": "BoardPostMediaUrl",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              },
              (v24/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "replyCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": (v25/*:: as any*/),
                "concreteType": "BoardCommentConnection",
                "kind": "LinkedField",
                "name": "comments",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "BoardCommentEdge",
                    "kind": "LinkedField",
                    "name": "edges",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "cursor",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "BoardComment",
                        "kind": "LinkedField",
                        "name": "node",
                        "plural": false,
                        "selections": [
                          (v12/*:: as any*/),
                          (v26/*:: as any*/),
                          (v6/*:: as any*/),
                          (v27/*:: as any*/),
                          (v28/*:: as any*/),
                          (v29/*:: as any*/),
                          (v30/*:: as any*/),
                          (v31/*:: as any*/),
                          (v22/*:: as any*/),
                          (v5/*:: as any*/),
                          (v38/*:: as any*/)
                        ],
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
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": (v25/*:: as any*/),
                "filters": [],
                "handle": "connection",
                "key": "BoardComments_comments",
                "kind": "LinkedHandle",
                "name": "comments"
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardPost",
                "kind": "LinkedField",
                "name": "predecessors",
                "plural": true,
                "selections": [
                  (v8/*:: as any*/),
                  (v13/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "BoardPostCloseState",
                    "kind": "LinkedField",
                    "name": "closed",
                    "plural": false,
                    "selections": [
                      (v14/*:: as any*/)
                    ],
                    "storageKey": null
                  },
                  (v6/*:: as any*/),
                  (v24/*:: as any*/),
                  (v39/*:: as any*/),
                  (v40/*:: as any*/),
                  (v30/*:: as any*/),
                  (v41/*:: as any*/),
                  (v31/*:: as any*/),
                  (v42/*:: as any*/),
                  (v12/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardPost",
                "kind": "LinkedField",
                "name": "successor",
                "plural": false,
                "selections": [
                  (v8/*:: as any*/),
                  (v13/*:: as any*/),
                  (v6/*:: as any*/),
                  (v24/*:: as any*/),
                  (v39/*:: as any*/),
                  (v40/*:: as any*/),
                  (v30/*:: as any*/),
                  (v41/*:: as any*/),
                  (v31/*:: as any*/),
                  (v42/*:: as any*/),
                  (v12/*:: as any*/)
                ],
                "storageKey": null
              },
              (v39/*:: as any*/),
              (v40/*:: as any*/),
              (v30/*:: as any*/),
              (v41/*:: as any*/),
              (v31/*:: as any*/),
              (v42/*:: as any*/),
              (v38/*:: as any*/),
              {
                "condition": "linked",
                "kind": "Condition",
                "passingValue": true,
                "selections": [
                  {
                    "alias": null,
                    "args": (v7/*:: as any*/),
                    "concreteType": "BoardComment",
                    "kind": "LinkedField",
                    "name": "comment",
                    "plural": false,
                    "selections": [
                      (v12/*:: as any*/),
                      (v26/*:: as any*/),
                      (v6/*:: as any*/),
                      (v27/*:: as any*/),
                      (v28/*:: as any*/),
                      (v29/*:: as any*/),
                      (v30/*:: as any*/),
                      (v31/*:: as any*/),
                      (v22/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "BoardComment",
                        "kind": "LinkedField",
                        "name": "ancestors",
                        "plural": true,
                        "selections": [
                          (v12/*:: as any*/),
                          (v26/*:: as any*/),
                          (v6/*:: as any*/),
                          (v27/*:: as any*/),
                          (v28/*:: as any*/),
                          (v29/*:: as any*/),
                          (v30/*:: as any*/),
                          (v31/*:: as any*/),
                          (v22/*:: as any*/),
                          (v43/*:: as any*/)
                        ],
                        "storageKey": null
                      },
                      (v43/*:: as any*/)
                    ],
                    "storageKey": null
                  }
                ]
              }
            ],
            "type": "BoardPost",
            "abstractKey": null
          },
          (v9/*:: as any*/),
          (v11/*:: as any*/),
          (v21/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "42d9c60e54cc2e92a1aa783a7c9dc69a",
    "id": "1a59e16d2484486070dced9d17815e5c54873a9e942223a89feedfe4c771b329",
    "metadata": {},
    "name": "BoardPostQuery",
    "operationKind": "query",
    "text": "query BoardPostQuery(\n  $postId: String!\n  $commentId: String!\n  $linked: Boolean!\n  $count: Int!\n) {\n  boardPost(id: $postId) {\n    __typename\n    ... on BoardPost {\n      author\n      ...BoardPost_post_yu5n1\n      comment(id: $commentId) @include(if: $linked) {\n        ...BoardComments_focus\n        id\n      }\n    }\n    ... on BoardPostNotFound {\n      postId\n    }\n    ... on BoardPostUnavailable {\n      detail\n    }\n    ... on Node {\n      __isNode: __typename\n      id\n    }\n  }\n}\n\nfragment AttachmentNodes_attachments on AttachmentResult {\n  __isAttachmentResult: __typename\n  __typename\n  ... on Attachment {\n    attachmentId\n    sha256\n    url\n    mimeType\n    kind\n    bytes\n    width\n    height\n    filename\n    origin\n  }\n  ... on AttachmentUnavailable {\n    attachmentId\n    detail\n  }\n}\n\nfragment BoardAudience_audience on BoardAudience {\n  __isBoardAudience: __typename\n  __typename\n  ... on BoardAudienceTargets {\n    targets\n  }\n  ... on BoardAudienceBroadcast {\n    broadcast\n  }\n}\n\nfragment BoardAuthorKarma_entry on BoardEntry {\n  __isBoardEntry: __typename\n  authorKarma\n  unreadableKarmaSources\n}\n\nfragment BoardComment_comment on BoardComment {\n  id\n  commentId\n  parent {\n    id\n  }\n  author\n  content\n  createdAtIso\n  audience {\n    __typename\n    ...BoardAudience_audience\n  }\n  attachments {\n    __typename\n    ...AttachmentNodes_attachments\n    ... on Node {\n      __isNode: __typename\n      id\n    }\n  }\n  ...BoardReactions_entry\n  ...BoardVotes_entry\n}\n\nfragment BoardComments_focus on BoardComment {\n  id\n  createdAt\n  author\n  ...BoardAuthorKarma_entry\n  ...BoardComment_comment\n  ancestors {\n    id\n    createdAt\n    author\n    ...BoardAuthorKarma_entry\n    ...BoardComment_comment\n  }\n}\n\nfragment BoardComments_post_yu5n1 on BoardPost {\n  id\n  author\n  visibility\n  ...BoardAuthorKarma_entry\n  replyCount\n  comments(first: $count) {\n    edges {\n      cursor\n      node {\n        id\n        createdAt\n        author\n        ...BoardAuthorKarma_entry\n        ...BoardComment_comment\n        __typename\n      }\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n  }\n}\n\nfragment BoardPostChain_post on BoardPost {\n  predecessors {\n    postId\n    title\n    closed {\n      summary\n    }\n    ...BoardPostHead_post\n    id\n  }\n  successor {\n    postId\n    title\n    ...BoardPostHead_post\n    id\n  }\n}\n\nfragment BoardPostHead_post on BoardPost {\n  title\n  author\n  visibility\n  hearth\n  pinned\n  createdAtIso\n  updatedAtIso\n  audience {\n    __typename\n    ...BoardAudience_audience\n  }\n  origin {\n    turnRef\n  }\n}\n\nfragment BoardPostModeration_post on BoardPost {\n  id\n  pinned\n}\n\nfragment BoardPost_post_yu5n1 on BoardPost {\n  id\n  postId\n  author\n  authorRevision\n  title\n  ...BoardAuthorKarma_entry\n  body\n  closed {\n    closedBy\n    summary\n  }\n  attachments {\n    __typename\n    ...AttachmentNodes_attachments\n    ... on Node {\n      __isNode: __typename\n      id\n    }\n  }\n  media {\n    __typename\n    ...BoardTypedMedia_media\n  }\n  ...BoardComments_post_yu5n1\n  ...BoardPostChain_post\n  ...BoardPostHead_post\n  ...BoardPostModeration_post\n  ...BoardReactions_entry\n  ...BoardVotes_entry\n}\n\nfragment BoardReactions_entry on BoardEntry {\n  __isBoardEntry: __typename\n  __typename\n  id\n  reactions {\n    emoji\n    count\n    reacted\n  }\n  supportedReactionEmojis\n}\n\nfragment BoardTypedMedia_media on BoardPostMedia {\n  __isBoardPostMedia: __typename\n  __typename\n  ... on BoardPostMediaArtifact {\n    kind\n    name\n    sha256\n    bytes\n  }\n  ... on BoardPostMediaUrl {\n    kind\n    name\n    url\n  }\n}\n\nfragment BoardVotes_entry on BoardEntry {\n  __isBoardEntry: __typename\n  __typename\n  id\n  votes\n  currentVote\n}\n"
  }
};
})();

(node as any).hash = "b5110ca81b9d5c202ad4d43c2fb28a3e";

export default node;
