/**
 * @generated SignedSource<<aad04996a108731d2752e420dd1ee836>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type GraphqlHivePublishOffReason = "NOT_STARTED" | "NO_STAMPED_COMMIT" | "SETTINGS" | "%future added value";
export type GraphqlHiveRetryReason = "NO_RESPONSE" | "PUBLISH_BUSY" | "RATE_LIMITED" | "SERVER_ERROR" | "%future added value";
export type GraphqlHiveSettingsState = "ABSENT" | "CONFIGURED" | "NOT_READ" | "REFUSED" | "%future added value";
export type GraphqlHiveStopReason = "ANSWER_TOO_LARGE" | "ERRORS_IN_BODY" | "NOT_SENT" | "REFUSED_STATUS" | "REJECTED" | "UNKNOWN_TYPENAME" | "UNREADABLE_BODY" | "%future added value";
export type GraphqlHiveStatusReadQuery$variables = Record<PropertyKey, never>;
export type GraphqlHiveStatusReadQuery$data = {
  readonly graphqlHiveStatus: {
    readonly publish: {
      readonly __typename: "GraphqlHivePublishOff";
      readonly offReason: GraphqlHivePublishOffReason;
    } | {
      readonly __typename: "GraphqlHivePublishPublished";
      readonly at: number;
      readonly initial: boolean;
      readonly link: string | null | undefined;
      readonly pairWriteError: string | null | undefined;
      readonly valid: boolean;
    } | {
      readonly __typename: "GraphqlHivePublishRetrying";
      readonly at: number;
      readonly detail: string;
      readonly httpStatus: number | null | undefined;
      readonly nextInSeconds: number;
      readonly retryReason: GraphqlHiveRetryReason;
    } | {
      readonly __typename: "GraphqlHivePublishSkipped";
      readonly sdlSha256: string;
    } | {
      readonly __typename: "GraphqlHivePublishStopped";
      readonly at: number;
      readonly detail: string;
      readonly httpStatus: number | null | undefined;
      readonly stopReason: GraphqlHiveStopReason;
    } | {
      readonly __typename: "GraphqlHivePublishWaiting";
      readonly at: number;
      readonly detail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly settings: GraphqlHiveSettingsState;
    readonly settingsProblems: ReadonlyArray<string>;
    readonly target: string | null | undefined;
  };
};
export type GraphqlHiveStatusReadQuery = {
  response: GraphqlHiveStatusReadQuery$data;
  variables: GraphqlHiveStatusReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "at",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "httpStatus",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "GraphqlHiveStatus",
    "kind": "LinkedField",
    "name": "graphqlHiveStatus",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "settings",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "target",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "settingsProblems",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "publish",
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
                "kind": "ScalarField",
                "name": "offReason",
                "storageKey": null
              }
            ],
            "type": "GraphqlHivePublishOff",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v0/*:: as any*/),
              (v1/*:: as any*/)
            ],
            "type": "GraphqlHivePublishWaiting",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sdlSha256",
                "storageKey": null
              }
            ],
            "type": "GraphqlHivePublishSkipped",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "initial",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "valid",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "link",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "pairWriteError",
                "storageKey": null
              }
            ],
            "type": "GraphqlHivePublishPublished",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "retryReason",
                "storageKey": null
              },
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "nextInSeconds",
                "storageKey": null
              },
              (v1/*:: as any*/)
            ],
            "type": "GraphqlHivePublishRetrying",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "stopReason",
                "storageKey": null
              },
              (v2/*:: as any*/),
              (v1/*:: as any*/)
            ],
            "type": "GraphqlHivePublishStopped",
            "abstractKey": null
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
    "name": "GraphqlHiveStatusReadQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "GraphqlHiveStatusReadQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "0bf124b6f56f1e7df26c45327bcbfb3b",
    "id": null,
    "metadata": {},
    "name": "GraphqlHiveStatusReadQuery",
    "operationKind": "query",
    "text": "query GraphqlHiveStatusReadQuery {\n  graphqlHiveStatus {\n    settings\n    target\n    settingsProblems\n    publish {\n      __typename\n      ... on GraphqlHivePublishOff {\n        offReason\n      }\n      ... on GraphqlHivePublishWaiting {\n        at\n        detail\n      }\n      ... on GraphqlHivePublishSkipped {\n        sdlSha256\n      }\n      ... on GraphqlHivePublishPublished {\n        at\n        initial\n        valid\n        link\n        pairWriteError\n      }\n      ... on GraphqlHivePublishRetrying {\n        at\n        retryReason\n        httpStatus\n        nextInSeconds\n        detail\n      }\n      ... on GraphqlHivePublishStopped {\n        at\n        stopReason\n        httpStatus\n        detail\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "d2ebed6dcb0101379e2f632059df1711";

export default node;
