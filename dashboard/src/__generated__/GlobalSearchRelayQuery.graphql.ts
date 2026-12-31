/**
 * @generated SignedSource<<2356a77dc0a1f010553bcdf79da01e4a>>
 * @relayHash c003b94a820faba07a4281cd609a895b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d2c5e4d9985f82f8d0fcaff4f0cd9705c16e14109bbb38ce0dacda1d08a39914

import { ConcreteRequest } from 'relay-runtime';
export type GlobalSearchBoardVisibility = "DIRECT" | "INTERNAL" | "PUBLIC" | "UNLISTED" | "%future added value";
export type GlobalSearchBucketStatus = "DEGRADED" | "OK" | "TRUNCATED" | "UNAUTHORIZED" | "UNSEARCHED" | "%future added value";
export type GlobalSearchDegradedReason = "BYTE_CAP_REACHED" | "FILE_CAP_REACHED" | "FILE_TRUNCATED" | "PARTIAL_CHECKOUT_READ" | "SANDBOX_UNSEARCHED" | "STORE_UNAVAILABLE" | "TIMEOUT" | "TRUNCATED" | "UNAUTHORIZED" | "%future added value";
export type GlobalSearchFileMatchKind = "CONTENT" | "PATH" | "%future added value";
export type GlobalSearchGoalPhase = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
export type GlobalSearchMemoKind = "BOOKMARK" | "COMMENT" | "DECISION" | "QUESTION" | "%future added value";
export type GlobalSearchSandboxBackend = "DOCKER" | "MICRO_VM" | "REMOTE_SSH" | "UNKNOWN" | "%future added value";
export type GlobalSearchSandboxSkipReason = "ENDPOINT_OWNED_TREE" | "HOST_ONLY_MODE" | "PROFILE_UNREADABLE" | "STOPPED_VM_NOT_BOOTED" | "%future added value";
export type GlobalSearchScope = "BOARD_COMMENTS" | "BOARD_POSTS" | "FILES" | "GOALS" | "MEMOS" | "TASKS" | "WIKI" | "%future added value";
export type GlobalSearchTaskStatus = "AWAITING_VERIFICATION" | "CANCELLED" | "CLAIMED" | "DONE" | "IN_PROGRESS" | "TODO" | "%future added value";
export type GlobalSearchRelayQuery$variables = {
  limitPerBucket?: number | null | undefined;
  query: string;
  scopes?: ReadonlyArray<GlobalSearchScope> | null | undefined;
};
export type GlobalSearchRelayQuery$data = {
  readonly globalSearch: {
    readonly buckets: ReadonlyArray<{
      readonly hitCount: number;
      readonly hits: ReadonlyArray<{
        readonly __typename: "GlobalSearchBoardCommentHit";
        readonly author: string;
        readonly commentId: string;
        readonly createdAt: string;
        readonly nodeId: string;
        readonly offset: number;
        readonly postId: string;
        readonly postTitle: string;
        readonly snippet: string;
      } | {
        readonly __typename: "GlobalSearchBoardPostHit";
        readonly author: string;
        readonly hearth: string | null | undefined;
        readonly nodeId: string;
        readonly postId: string;
        readonly replyCount: number;
        readonly snippet: string;
        readonly title: string;
        readonly updatedAt: string;
        readonly visibility: GlobalSearchBoardVisibility;
      } | {
        readonly __typename: "GlobalSearchFileHit";
        readonly matchKind: GlobalSearchFileMatchKind;
        readonly matchedLine: number | null | undefined;
        readonly path: string;
        readonly repositoryId: string;
        readonly repositoryName: string;
        readonly snippet: string;
      } | {
        readonly __typename: "GlobalSearchGoalHit";
        readonly goalId: string;
        readonly nodeId: string;
        readonly phase: GlobalSearchGoalPhase;
        readonly priority: number;
        readonly snippet: string;
        readonly title: string;
        readonly updatedAt: string;
      } | {
        readonly __typename: "GlobalSearchMemoHit";
        readonly author: string;
        readonly kind: GlobalSearchMemoKind;
        readonly memoLine: number;
        readonly path: string;
        readonly repositoryId: string;
        readonly repositoryName: string;
        readonly text: string;
      } | {
        readonly __typename: "GlobalSearchTaskHit";
        readonly assignee: string | null | undefined;
        readonly nodeId: string;
        readonly priority: number;
        readonly snippet: string;
        readonly status: GlobalSearchTaskStatus;
        readonly taskId: string;
        readonly title: string;
        readonly updatedAt: string;
      } | {
        readonly __typename: "GlobalSearchWikiHit";
        readonly nodeId: string;
        readonly score: number;
        readonly slug: string;
        readonly snippet: string;
        readonly snippetLine: number | null | undefined;
        readonly summary: string;
        readonly tags: ReadonlyArray<string>;
        readonly title: string;
        readonly updated: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      }>;
      readonly scope: GlobalSearchScope;
      readonly searchedRootCount: number;
      readonly status: GlobalSearchBucketStatus;
      readonly truncated: boolean;
      readonly unsearchedSandboxCount: number;
    }>;
    readonly degradedBuckets: ReadonlyArray<{
      readonly message: string;
      readonly reason: GlobalSearchDegradedReason;
      readonly scope: GlobalSearchScope;
    }>;
    readonly limitPerBucket: number;
    readonly query: string;
    readonly scopes: ReadonlyArray<GlobalSearchScope>;
    readonly totalHitCount: number;
    readonly unsearchedSandboxes: ReadonlyArray<{
      readonly backend: GlobalSearchSandboxBackend;
      readonly keeper: string;
      readonly message: string;
      readonly reason: GlobalSearchSandboxSkipReason;
    }>;
  };
};
export type GlobalSearchRelayQuery = {
  response: GlobalSearchRelayQuery$data;
  variables: GlobalSearchRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limitPerBucket"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "query"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "scopes"
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "scope",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "nodeId",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "snippet",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "author",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAt",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "priority",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "repositoryId",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "repositoryName",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "path",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "message",
  "storageKey": null
},
v17 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "limitPerBucket",
        "variableName": "limitPerBucket"
      },
      {
        "kind": "Variable",
        "name": "query",
        "variableName": "query"
      },
      {
        "kind": "Variable",
        "name": "scopes",
        "variableName": "scopes"
      }
    ],
    "concreteType": "GlobalSearchResult",
    "kind": "LinkedField",
    "name": "globalSearch",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "query",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "limitPerBucket",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "scopes",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "totalHitCount",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "GlobalSearchBucket",
        "kind": "LinkedField",
        "name": "buckets",
        "plural": true,
        "selections": [
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "hitCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "truncated",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "searchedRootCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unsearchedSandboxCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "hits",
            "plural": true,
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
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "hearth",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "visibility",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "replyCount",
                    "storageKey": null
                  },
                  (v10/*:: as any*/)
                ],
                "type": "GlobalSearchBoardPostHit",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "commentId",
                    "storageKey": null
                  },
                  (v6/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "postTitle",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "offset",
                    "storageKey": null
                  },
                  (v9/*:: as any*/),
                  (v8/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "createdAt",
                    "storageKey": null
                  }
                ],
                "type": "GlobalSearchBoardCommentHit",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "slug",
                    "storageKey": null
                  },
                  (v7/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "summary",
                    "storageKey": null
                  },
                  (v8/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "snippetLine",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "score",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "updated",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "tags",
                    "storageKey": null
                  }
                ],
                "type": "GlobalSearchWikiHit",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "taskId",
                    "storageKey": null
                  },
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v4/*:: as any*/),
                  (v11/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "assignee",
                    "storageKey": null
                  },
                  (v10/*:: as any*/)
                ],
                "type": "GlobalSearchTaskHit",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "goalId",
                    "storageKey": null
                  },
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "phase",
                    "storageKey": null
                  },
                  (v11/*:: as any*/),
                  (v10/*:: as any*/)
                ],
                "type": "GlobalSearchGoalHit",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v12/*:: as any*/),
                  (v13/*:: as any*/),
                  (v14/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "matchedLine",
                    "storageKey": null
                  },
                  (v8/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "matchKind",
                    "storageKey": null
                  }
                ],
                "type": "GlobalSearchFileHit",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v12/*:: as any*/),
                  (v13/*:: as any*/),
                  (v14/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "memoLine",
                    "storageKey": null
                  },
                  (v9/*:: as any*/),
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
                    "name": "text",
                    "storageKey": null
                  }
                ],
                "type": "GlobalSearchMemoHit",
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
        "concreteType": "GlobalSearchDegradedBucket",
        "kind": "LinkedField",
        "name": "degradedBuckets",
        "plural": true,
        "selections": [
          (v3/*:: as any*/),
          (v15/*:: as any*/),
          (v16/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "GlobalSearchUnsearchedSandbox",
        "kind": "LinkedField",
        "name": "unsearchedSandboxes",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeper",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "backend",
            "storageKey": null
          },
          (v15/*:: as any*/),
          (v16/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "GlobalSearchRelayQuery",
    "selections": (v17/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "GlobalSearchRelayQuery",
    "selections": (v17/*:: as any*/)
  },
  "params": {
    "cacheID": "c003b94a820faba07a4281cd609a895b",
    "id": "d2c5e4d9985f82f8d0fcaff4f0cd9705c16e14109bbb38ce0dacda1d08a39914",
    "metadata": {},
    "name": "GlobalSearchRelayQuery",
    "operationKind": "query",
    "text": "query GlobalSearchRelayQuery(\n  $query: String!\n  $scopes: [GlobalSearchScope!]\n  $limitPerBucket: Int\n) {\n  globalSearch(query: $query, scopes: $scopes, limitPerBucket: $limitPerBucket) {\n    query\n    limitPerBucket\n    scopes\n    totalHitCount\n    buckets {\n      scope\n      status\n      hitCount\n      truncated\n      searchedRootCount\n      unsearchedSandboxCount\n      hits {\n        __typename\n        ... on GlobalSearchBoardPostHit {\n          nodeId\n          postId\n          title\n          snippet\n          author\n          hearth\n          visibility\n          replyCount\n          updatedAt\n        }\n        ... on GlobalSearchBoardCommentHit {\n          nodeId\n          commentId\n          postId\n          postTitle\n          offset\n          author\n          snippet\n          createdAt\n        }\n        ... on GlobalSearchWikiHit {\n          nodeId\n          slug\n          title\n          summary\n          snippet\n          snippetLine\n          score\n          updated\n          tags\n        }\n        ... on GlobalSearchTaskHit {\n          nodeId\n          taskId\n          title\n          snippet\n          status\n          priority\n          assignee\n          updatedAt\n        }\n        ... on GlobalSearchGoalHit {\n          nodeId\n          goalId\n          title\n          snippet\n          phase\n          priority\n          updatedAt\n        }\n        ... on GlobalSearchFileHit {\n          repositoryId\n          repositoryName\n          path\n          matchedLine\n          snippet\n          matchKind\n        }\n        ... on GlobalSearchMemoHit {\n          repositoryId\n          repositoryName\n          path\n          memoLine\n          author\n          kind\n          text\n        }\n      }\n    }\n    degradedBuckets {\n      scope\n      reason\n      message\n    }\n    unsearchedSandboxes {\n      keeper\n      backend\n      reason\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "b18fe11e47feadad9abc7bb42c36f9d8";

export default node;
