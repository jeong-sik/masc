/**
 * @generated SignedSource<<a9c7d5dc891a002c9a63837ed9483d18>>
 * @relayHash 99e1a6fb22fdc06d2a27be6ddcc0bba0
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 44a5e6611f5cb997ccaafeb4dea6e9f1b8fc6a2a6e7537b59f9d07370e96bb62

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ReposReadsQuery$variables = Record<PropertyKey, never>;
export type ReposReadsQuery$data = {
  readonly " $fragmentSpreads": FragmentRefs<"ReposTab_query">;
};
export type ReposReadsQuery = {
  response: ReposReadsQuery$data;
  variables: ReposReadsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observedAt",
  "storageKey": null
},
v3 = [
  (v0/*:: as any*/)
],
v4 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v5 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ReposReadsQuery",
    "selections": [
      {
        "args": null,
        "kind": "FragmentSpread",
        "name": "ReposTab_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ReposReadsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "Repository",
        "kind": "LinkedField",
        "name": "repositories",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "repositoryId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "name",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "resolvedLocalPath",
            "storageKey": null
          },
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "autoSync",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "updatedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "pulls",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "undecodable",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PullRequest",
                    "kind": "LinkedField",
                    "name": "pulls",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "draft",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "checks",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "review",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "mergeable",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "headReview",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "headApproved",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "number",
                        "storageKey": null
                      },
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
                        "name": "keeper",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "title",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  (v2/*:: as any*/)
                ],
                "type": "PullsRead",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "failure",
                    "plural": false,
                    "selections": [
                      (v1/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": (v3/*:: as any*/),
                        "type": "PullsForbidden",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v3/*:: as any*/),
                        "type": "PullsHttpStatus",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "messages",
                            "storageKey": null
                          }
                        ],
                        "type": "PullsGraphqlErrors",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v4/*:: as any*/),
                        "type": "PullsTransportFailed",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v4/*:: as any*/),
                        "type": "PullsResponseUnreadable",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ],
                "type": "PullsFailed",
                "abstractKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "errorMessage",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "slug",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RepositoryPulls",
        "kind": "LinkedField",
        "name": "repositoryPulls",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "repositoriesError",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "reader",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": (v5/*:: as any*/),
                "type": "PullsReaderDeclarationInvalid",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "error",
                    "storageKey": null
                  }
                ],
                "type": "PullsReaderTokenUnreadable",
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
            "name": "keepers",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": (v5/*:: as any*/),
                "type": "PullsKeepersListFailed",
                "abstractKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "99e1a6fb22fdc06d2a27be6ddcc0bba0",
    "id": "44a5e6611f5cb997ccaafeb4dea6e9f1b8fc6a2a6e7537b59f9d07370e96bb62",
    "metadata": {},
    "name": "ReposReadsQuery",
    "operationKind": "query",
    "text": "query ReposReadsQuery {\n  ...ReposTab_query\n}\n\nfragment ReposDetail_repository on Repository {\n  repositoryId\n  name\n  resolvedLocalPath\n  status\n  errorMessage\n  updatedAt\n  slug\n  ...ReposPulls_repository\n}\n\nfragment ReposList_reading on RepositoryPulls {\n  repositoriesError\n}\n\nfragment ReposList_repositories on Repository {\n  repositoryId\n  name\n  status\n  autoSync\n  updatedAt\n  pulls {\n    __typename\n    ... on PullsNotRead {\n      __typename\n    }\n    ... on PullsNotGithub {\n      __typename\n    }\n    ... on PullsRead {\n      undecodable\n      pulls {\n        draft\n        checks\n        review\n        mergeable\n        headReview\n        headApproved\n      }\n    }\n  }\n}\n\nfragment ReposPulls_reading on RepositoryPulls {\n  repositoriesError\n  reader {\n    __typename\n    ... on PullsReaderReady {\n      __typename\n    }\n    ... on PullsReaderNotDeclared {\n      __typename\n    }\n    ... on PullsReaderDeclarationInvalid {\n      reason\n    }\n    ... on PullsReaderTokenUnreadable {\n      error\n    }\n  }\n  keepers {\n    __typename\n    ... on PullsKeepersNotListed {\n      __typename\n    }\n    ... on PullsKeepersListFailed {\n      reason\n    }\n  }\n}\n\nfragment ReposPulls_repository on Repository {\n  slug\n  pulls {\n    __typename\n    ... on PullsNotRead {\n      __typename\n    }\n    ... on PullsNotGithub {\n      __typename\n    }\n    ... on PullsRead {\n      observedAt\n      undecodable\n      pulls {\n        number\n        draft\n        checks\n        review\n        mergeable\n        headReview\n        headApproved\n        author\n        keeper\n        title\n      }\n    }\n    ... on PullsFailed {\n      observedAt\n      failure {\n        __typename\n        ... on PullsRepositoryNotVisible {\n          __typename\n        }\n        ... on PullsTokenRejected {\n          __typename\n        }\n        ... on PullsRateLimited {\n          __typename\n        }\n        ... on PullsForbidden {\n          status\n        }\n        ... on PullsHttpStatus {\n          status\n        }\n        ... on PullsGraphqlErrors {\n          messages\n        }\n        ... on PullsTransportFailed {\n          message\n        }\n        ... on PullsResponseUnreadable {\n          message\n        }\n      }\n    }\n  }\n}\n\nfragment ReposTab_query on Query {\n  repositories {\n    repositoryId\n    name\n    resolvedLocalPath\n    ...ReposList_repositories\n    ...ReposDetail_repository\n    id\n  }\n  repositoryPulls {\n    ...ReposList_reading\n    ...ReposPulls_reading\n  }\n}\n"
  }
};
})();

(node as any).hash = "e8cd752028d94e6fdb5b96123710feed";

export default node;
