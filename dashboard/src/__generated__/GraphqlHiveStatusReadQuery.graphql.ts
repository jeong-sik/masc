/**
 * @generated SignedSource<<0c48b9e57b01eb6b19665508a6d06077>>
 * @relayHash 6ebad97538620a4b4e2210112ee1598d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID fdff2b70d340e33795e3e42791bc4a3d91f64270acf7fa22c8094c4198e879e9

import { ConcreteRequest } from 'relay-runtime';
export type GraphqlHivePublishOffReason = "NOT_STARTED" | "NO_STAMPED_COMMIT" | "SETTINGS" | "%future added value";
export type GraphqlHiveRetryReason = "NO_RESPONSE" | "PUBLISH_BUSY" | "RATE_LIMITED" | "SERVER_ERROR" | "%future added value";
export type GraphqlHiveSettingsState = "ABSENT" | "CONFIGURED" | "NOT_READ" | "REFUSED" | "%future added value";
export type GraphqlHiveStopReason = "ANSWER_TOO_LARGE" | "ERRORS_IN_BODY" | "NOT_SENT" | "REFUSED_STATUS" | "REJECTED" | "UNKNOWN_TYPENAME" | "UNREADABLE_BODY" | "%future added value";
export type GraphqlHiveUsageFailureReason = "ANSWER_TOO_LARGE" | "COUNT_MISMATCH" | "NOT_SENT" | "NO_RESPONSE" | "RATE_LIMITED" | "REFUSED_STATUS" | "SERVER_ERROR" | "UNREADABLE_ANSWER" | "%future added value";
export type GraphqlHiveUsageMode = "RATE_LIMITED" | "RETRYING" | "SENDING" | "STOPPED_UNTIL_NEW_RECORD" | "STOPPED_UNTIL_RESTART" | "WAITING_FOR_TOKEN" | "%future added value";
export type GraphqlHiveUsageOffReason = "NOT_STARTED" | "SETTINGS" | "%future added value";
export type GraphqlHiveStatusReadQuery$variables = Record<PropertyKey, never>;
export type GraphqlHiveStatusReadQuery$data = {
  readonly graphqlHiveStatus: {
    readonly deployment: {
      readonly __typename: "GraphqlHiveDeploymentDeployed";
      readonly appVersion: string;
      readonly at: number;
      readonly documents: number;
      readonly pairWriteError: string | null | undefined;
    } | {
      readonly __typename: "GraphqlHiveDeploymentNoDocuments";
      readonly detail: string;
    } | {
      readonly __typename: "GraphqlHiveDeploymentRetired";
      readonly appVersion: string;
      readonly at: number;
    } | {
      readonly __typename: "GraphqlHiveDeploymentRetrying";
      readonly at: number;
      readonly detail: string;
      readonly httpStatus: number | null | undefined;
      readonly nextInSeconds: number;
      readonly retryReason: GraphqlHiveRetryReason;
    } | {
      readonly __typename: "GraphqlHiveDeploymentSkipped";
      readonly appVersion: string;
    } | {
      readonly __typename: "GraphqlHiveDeploymentStopped";
      readonly at: number;
      readonly detail: string;
      readonly httpStatus: number | null | undefined;
      readonly stopReason: GraphqlHiveStopReason;
    } | {
      readonly __typename: "GraphqlHiveDeploymentWaiting";
      readonly at: number;
      readonly detail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    } | null | undefined;
    readonly publish: {
      readonly __typename: "GraphqlHivePublishEnded";
      readonly at: number;
      readonly detail: string;
    } | {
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
    readonly usage: {
      readonly __typename: "GraphqlHiveUsageEnded";
      readonly at: number;
      readonly detail: string;
    } | {
      readonly __typename: "GraphqlHiveUsageOff";
      readonly offReason: GraphqlHiveUsageOffReason;
    } | {
      readonly __typename: "GraphqlHiveUsageRunning";
      readonly bufferFull: number;
      readonly buffered: number;
      readonly hiveRejected: number;
      readonly lastFailure: {
        readonly at: number;
        readonly detail: string;
        readonly failureReason: GraphqlHiveUsageFailureReason;
        readonly httpStatus: number | null | undefined;
      } | null | undefined;
      readonly lastSuccessAt: number | null | undefined;
      readonly mode: GraphqlHiveUsageMode;
      readonly oldestUnsentAt: number | null | undefined;
      readonly resultUnknown: number;
      readonly sent: number;
      readonly startedAt: number;
      readonly waitingReason: string | null | undefined;
    } | {
      readonly __typename: "GraphqlHiveUsageTokenUnread";
      readonly detail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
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
  "name": "__typename",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "offReason",
    "storageKey": null
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "at",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v4 = [
  (v2/*:: as any*/),
  (v3/*:: as any*/)
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pairWriteError",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "httpStatus",
  "storageKey": null
},
v7 = [
  (v2/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "retryReason",
    "storageKey": null
  },
  (v6/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "nextInSeconds",
    "storageKey": null
  },
  (v3/*:: as any*/)
],
v8 = [
  (v2/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "stopReason",
    "storageKey": null
  },
  (v6/*:: as any*/),
  (v3/*:: as any*/)
],
v9 = [
  (v3/*:: as any*/)
],
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "appVersion",
  "storageKey": null
},
v11 = [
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
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v1/*:: as any*/),
            "type": "GraphqlHivePublishOff",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v4/*:: as any*/),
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
              (v2/*:: as any*/),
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
              (v5/*:: as any*/)
            ],
            "type": "GraphqlHivePublishPublished",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v7/*:: as any*/),
            "type": "GraphqlHivePublishRetrying",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v8/*:: as any*/),
            "type": "GraphqlHivePublishStopped",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v4/*:: as any*/),
            "type": "GraphqlHivePublishEnded",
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
        "name": "deployment",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v9/*:: as any*/),
            "type": "GraphqlHiveDeploymentNoDocuments",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v4/*:: as any*/),
            "type": "GraphqlHiveDeploymentWaiting",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v10/*:: as any*/)
            ],
            "type": "GraphqlHiveDeploymentSkipped",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v2/*:: as any*/),
              (v10/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "documents",
                "storageKey": null
              },
              (v5/*:: as any*/)
            ],
            "type": "GraphqlHiveDeploymentDeployed",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v2/*:: as any*/),
              (v10/*:: as any*/)
            ],
            "type": "GraphqlHiveDeploymentRetired",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v7/*:: as any*/),
            "type": "GraphqlHiveDeploymentRetrying",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v8/*:: as any*/),
            "type": "GraphqlHiveDeploymentStopped",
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
        "name": "usage",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v1/*:: as any*/),
            "type": "GraphqlHiveUsageOff",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v9/*:: as any*/),
            "type": "GraphqlHiveUsageTokenUnread",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "startedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "mode",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "waitingReason",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sent",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "bufferFull",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "hiveRejected",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "resultUnknown",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "buffered",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "oldestUnsentAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastSuccessAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "GraphqlHiveUsageFailure",
                "kind": "LinkedField",
                "name": "lastFailure",
                "plural": false,
                "selections": [
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "failureReason",
                    "storageKey": null
                  },
                  (v6/*:: as any*/),
                  (v3/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GraphqlHiveUsageRunning",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v4/*:: as any*/),
            "type": "GraphqlHiveUsageEnded",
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
    "selections": (v11/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "GraphqlHiveStatusReadQuery",
    "selections": (v11/*:: as any*/)
  },
  "params": {
    "cacheID": "6ebad97538620a4b4e2210112ee1598d",
    "id": "fdff2b70d340e33795e3e42791bc4a3d91f64270acf7fa22c8094c4198e879e9",
    "metadata": {},
    "name": "GraphqlHiveStatusReadQuery",
    "operationKind": "query",
    "text": "query GraphqlHiveStatusReadQuery {\n  graphqlHiveStatus {\n    settings\n    target\n    settingsProblems\n    publish {\n      __typename\n      ... on GraphqlHivePublishOff {\n        offReason\n      }\n      ... on GraphqlHivePublishWaiting {\n        at\n        detail\n      }\n      ... on GraphqlHivePublishSkipped {\n        sdlSha256\n      }\n      ... on GraphqlHivePublishPublished {\n        at\n        initial\n        valid\n        link\n        pairWriteError\n      }\n      ... on GraphqlHivePublishRetrying {\n        at\n        retryReason\n        httpStatus\n        nextInSeconds\n        detail\n      }\n      ... on GraphqlHivePublishStopped {\n        at\n        stopReason\n        httpStatus\n        detail\n      }\n      ... on GraphqlHivePublishEnded {\n        at\n        detail\n      }\n    }\n    deployment {\n      __typename\n      ... on GraphqlHiveDeploymentNoDocuments {\n        detail\n      }\n      ... on GraphqlHiveDeploymentWaiting {\n        at\n        detail\n      }\n      ... on GraphqlHiveDeploymentSkipped {\n        appVersion\n      }\n      ... on GraphqlHiveDeploymentDeployed {\n        at\n        appVersion\n        documents\n        pairWriteError\n      }\n      ... on GraphqlHiveDeploymentRetired {\n        at\n        appVersion\n      }\n      ... on GraphqlHiveDeploymentRetrying {\n        at\n        retryReason\n        httpStatus\n        nextInSeconds\n        detail\n      }\n      ... on GraphqlHiveDeploymentStopped {\n        at\n        stopReason\n        httpStatus\n        detail\n      }\n    }\n    usage {\n      __typename\n      ... on GraphqlHiveUsageOff {\n        offReason\n      }\n      ... on GraphqlHiveUsageTokenUnread {\n        detail\n      }\n      ... on GraphqlHiveUsageRunning {\n        startedAt\n        mode\n        waitingReason\n        sent\n        bufferFull\n        hiveRejected\n        resultUnknown\n        buffered\n        oldestUnsentAt\n        lastSuccessAt\n        lastFailure {\n          at\n          failureReason\n          httpStatus\n          detail\n        }\n      }\n      ... on GraphqlHiveUsageEnded {\n        at\n        detail\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "01170a48e94c5f21e6ff7277552cf203";

export default node;
