/**
 * @generated SignedSource<<e10a2f119354afa3d96438d7b7d71278>>
 * @relayHash 2ba7039cbcc9280fd91f8714e722488b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7bc6c61472344697dd3ee65174ca76e4fd68978f3fa13701ff1607240c443d2c

import { ConcreteRequest } from 'relay-runtime';
export type ModelBilling = "API_KEY" | "LOCAL" | "SUBSCRIPTION" | "%future added value";
export type ModelJobLack = "ABLE_ACCOUNT" | "MODEL" | "OUTPUT_LIMIT" | "TABLE" | "%future added value";
export type ModelMediaSeatKind = "MAKES_IMAGES" | "READS_IMAGES" | "%future added value";
export type ModelServiceKind = "API" | "CLIENT" | "%future added value";
export type ModelServiceStart = "BY_KEEPER" | "FIRST" | "%future added value";
export type ModelUsageWindow = "BALANCE" | "CURRENT" | "EXTRA_CREDIT" | "FIVE_HOUR" | "FIVE_HOUR_EXTRA" | "FREE_REQUESTS" | "INCLUDED_CREDIT" | "KEY_CREDIT" | "KEY_SPEND" | "MINUTES" | "MONTH" | "OTHER" | "PURCHASED_CREDIT" | "SESSION" | "SEVEN_DAY" | "SEVEN_DAY_EXTRA" | "TOOL_CALLS" | "WHOLE_PLAN" | "%future added value";
export type RuntimeStandingCause = "CONNECTION" | "CREDENTIAL" | "KEY_MISSING" | "PAYMENT" | "PROGRAM_MISSING" | "PROVIDER" | "RATE" | "REQUEST" | "WINDOW" | "%future added value";
export type RuntimeStandingState = "BLOCKED" | "BLOCKED_ACCOUNT" | "DEFERRED" | "UNVERIFIED" | "VERIFIED" | "%future added value";
export type RuntimeStandingUntilBy = "MASC" | "PROVIDER" | "%future added value";
export type modelsScreenQuery$variables = Record<PropertyKey, never>;
export type modelsScreenQuery$data = {
  readonly modelSettings: {
    readonly changedRevision: string | null | undefined;
    readonly contextCap: number | null | undefined;
    readonly defaultOrder: string | null | undefined;
    readonly generatedAt: string;
    readonly jobs: ReadonlyArray<{
      readonly answersNow: {
        readonly account: string;
        readonly step: number;
      } | null | undefined;
      readonly description: string | null | undefined;
      readonly enabled: boolean;
      readonly followsDefault: boolean;
      readonly lacks: ModelJobLack | null | undefined;
      readonly maxOutputTokens: number | null | undefined;
      readonly name: string;
      readonly required: boolean;
      readonly resumesAt: number | null | undefined;
      readonly steps: ReadonlyArray<{
        readonly calls: ReadonlyArray<{
          readonly account: string;
          readonly enabled: boolean;
          readonly standing: {
            readonly cause: RuntimeStandingCause | null | undefined;
            readonly state: RuntimeStandingState;
            readonly until: {
              readonly at: number;
              readonly by: RuntimeStandingUntilBy;
            } | null | undefined;
          } | null | undefined;
        }>;
        readonly effort: string | null | undefined;
        readonly model: string;
        readonly ownAccounts: ReadonlyArray<string> | null | undefined;
        readonly refusal: string | null | undefined;
        readonly request: ReadonlyArray<{
          readonly key: string;
          readonly valueJson: string;
        }>;
        readonly service: string;
        readonly thinking: boolean | null | undefined;
        readonly window: number | null | undefined;
      }>;
    }>;
    readonly keepers: ReadonlyArray<{
      readonly followsDefault: boolean;
      readonly lastAnswered: {
        readonly at: number;
        readonly effort: string | null | undefined;
        readonly model: string | null | undefined;
        readonly runtimeId: string;
      } | null | undefined;
      readonly name: string;
      readonly next: {
        readonly account: string;
        readonly order: string;
        readonly step: number;
      } | null | undefined;
      readonly nextAfter: ReadonlyArray<{
        readonly account: string;
        readonly order: string;
        readonly step: number;
      }>;
      readonly order: string | null | undefined;
      readonly resumesAt: number | null | undefined;
      readonly skipped: ReadonlyArray<{
        readonly account: string;
        readonly order: string;
        readonly standing: {
          readonly cause: RuntimeStandingCause | null | undefined;
          readonly state: RuntimeStandingState;
          readonly until: {
            readonly at: number;
            readonly by: RuntimeStandingUntilBy;
          } | null | undefined;
        };
        readonly step: number;
      }>;
    }>;
    readonly media: ReadonlyArray<{
      readonly answersNow: {
        readonly account: string;
        readonly step: number;
      } | null | undefined;
      readonly picked: {
        readonly account: string;
        readonly effort: string | null | undefined;
        readonly model: string;
      } | null | undefined;
      readonly seat: ModelMediaSeatKind;
      readonly step: {
        readonly calls: ReadonlyArray<{
          readonly account: string;
          readonly enabled: boolean;
          readonly standing: {
            readonly cause: RuntimeStandingCause | null | undefined;
            readonly state: RuntimeStandingState;
            readonly until: {
              readonly at: number;
              readonly by: RuntimeStandingUntilBy;
            } | null | undefined;
          } | null | undefined;
        }>;
        readonly effort: string | null | undefined;
        readonly model: string;
        readonly ownAccounts: ReadonlyArray<string> | null | undefined;
        readonly refusal: string | null | undefined;
        readonly request: ReadonlyArray<{
          readonly key: string;
          readonly valueJson: string;
        }>;
        readonly service: string;
        readonly thinking: boolean | null | undefined;
        readonly window: number | null | undefined;
      } | null | undefined;
    }>;
    readonly orders: ReadonlyArray<{
      readonly answersNow: {
        readonly account: string;
        readonly step: number;
      } | null | undefined;
      readonly contextLimit: number | null | undefined;
      readonly goesOnToSpare: boolean;
      readonly name: string;
      readonly resumesAt: number | null | undefined;
      readonly spareUnreached: ReadonlyArray<number>;
      readonly steps: ReadonlyArray<{
        readonly calls: ReadonlyArray<{
          readonly account: string;
          readonly enabled: boolean;
          readonly standing: {
            readonly cause: RuntimeStandingCause | null | undefined;
            readonly state: RuntimeStandingState;
            readonly until: {
              readonly at: number;
              readonly by: RuntimeStandingUntilBy;
            } | null | undefined;
          } | null | undefined;
        }>;
        readonly effort: string | null | undefined;
        readonly model: string;
        readonly ownAccounts: ReadonlyArray<string> | null | undefined;
        readonly refusal: string | null | undefined;
        readonly request: ReadonlyArray<{
          readonly key: string;
          readonly valueJson: string;
        }>;
        readonly service: string;
        readonly thinking: boolean | null | undefined;
        readonly window: number | null | undefined;
      }>;
      readonly takesSpare: boolean;
      readonly window: number | null | undefined;
    }>;
    readonly patches: ReadonlyArray<{
      readonly followsDefault: boolean;
      readonly id: string;
      readonly name: string;
      readonly orders: ReadonlyArray<string>;
    }>;
    readonly refusal: string | null | undefined;
    readonly revision: string;
    readonly running: boolean;
    readonly services: ReadonlyArray<{
      readonly accounts: ReadonlyArray<{
        readonly accountFactNotedAt: number | null | undefined;
        readonly billing: ModelBilling;
        readonly enabled: boolean;
        readonly label: string;
        readonly listsModels: boolean;
        readonly login: string | null | undefined;
        readonly loginCommand: string | null | undefined;
        readonly maxConcurrent: number | null | undefined;
        readonly name: string;
        readonly place: number | null | undefined;
        readonly routeRevision: string;
        readonly sameLoginAs: ReadonlyArray<string>;
        readonly scopeId: string | null | undefined;
        readonly standing: {
          readonly cause: RuntimeStandingCause | null | undefined;
          readonly state: RuntimeStandingState;
          readonly until: {
            readonly at: number;
            readonly by: RuntimeStandingUntilBy;
          } | null | undefined;
        } | null | undefined;
        readonly usage: ReadonlyArray<{
          readonly currency: string | null | undefined;
          readonly label: string | null | undefined;
          readonly minutes: number | null | undefined;
          readonly observedAt: number;
          readonly remaining: number | null | undefined;
          readonly resetsAt: number | null | undefined;
          readonly usedFraction: number | null | undefined;
          readonly window: ModelUsageWindow;
        }>;
      }>;
      readonly kind: ModelServiceKind;
      readonly label: string;
      readonly name: string;
      readonly offers: ReadonlyArray<{
        readonly described: boolean;
        readonly efforts: ReadonlyArray<string> | null | undefined;
        readonly makesImages: boolean | null | undefined;
        readonly model: string;
        readonly takesImages: boolean | null | undefined;
        readonly takesTools: boolean;
        readonly thinkingSwitch: boolean;
        readonly unverifiedEfforts: ReadonlyArray<string> | null | undefined;
        readonly window: number | null | undefined;
      }>;
      readonly start: ModelServiceStart;
      readonly undecided: boolean;
      readonly unknownModelEfforts: ReadonlyArray<string> | null | undefined;
    }>;
    readonly spareOrder: string | null | undefined;
  };
};
export type modelsScreenQuery = {
  response: modelsScreenQuery$data;
  variables: modelsScreenQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "refusal",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "window",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "model",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "effort",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "account",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "enabled",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "at",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeStanding",
  "kind": "LinkedField",
  "name": "standing",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "state",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "cause",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "RuntimeStandingUntil",
      "kind": "LinkedField",
      "name": "until",
      "plural": false,
      "selections": [
        (v7/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "by",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v9 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "service",
    "storageKey": null
  },
  (v3/*:: as any*/),
  (v4/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "thinking",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "ownAccounts",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "ModelRequestValue",
    "kind": "LinkedField",
    "name": "request",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "key",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "valueJson",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  (v2/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": "ModelCall",
    "kind": "LinkedField",
    "name": "calls",
    "plural": true,
    "selections": [
      (v5/*:: as any*/),
      (v6/*:: as any*/),
      (v8/*:: as any*/)
    ],
    "storageKey": null
  },
  (v0/*:: as any*/)
],
v10 = {
  "alias": null,
  "args": null,
  "concreteType": "ModelStep",
  "kind": "LinkedField",
  "name": "steps",
  "plural": true,
  "selections": (v9/*:: as any*/),
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "step",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "concreteType": "ModelPosition",
  "kind": "LinkedField",
  "name": "answersNow",
  "plural": false,
  "selections": [
    (v11/*:: as any*/),
    (v5/*:: as any*/)
  ],
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "resumesAt",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "label",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "order",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "followsDefault",
  "storageKey": null
},
v17 = [
  (v15/*:: as any*/),
  (v11/*:: as any*/),
  (v5/*:: as any*/)
],
v18 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "ModelSettings",
    "kind": "LinkedField",
    "name": "modelSettings",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "generatedAt",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "revision",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "running",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "changedRevision",
        "storageKey": null
      },
      (v0/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "contextCap",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "defaultOrder",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "spareOrder",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelOrder",
        "kind": "LinkedField",
        "name": "orders",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "contextLimit",
            "storageKey": null
          },
          (v2/*:: as any*/),
          (v10/*:: as any*/),
          (v12/*:: as any*/),
          (v13/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "spareUnreached",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "takesSpare",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "goesOnToSpare",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelService",
        "kind": "LinkedField",
        "name": "services",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          (v14/*:: as any*/),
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
            "name": "start",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "undecided",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelAccount",
            "kind": "LinkedField",
            "name": "accounts",
            "plural": true,
            "selections": [
              (v1/*:: as any*/),
              (v14/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "place",
                "storageKey": null
              },
              (v6/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "billing",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "login",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "loginCommand",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sameLoginAs",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "scopeId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "routeRevision",
                "storageKey": null
              },
              (v8/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "accountFactNotedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "ModelUsage",
                "kind": "LinkedField",
                "name": "usage",
                "plural": true,
                "selections": [
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "minutes",
                    "storageKey": null
                  },
                  (v14/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "usedFraction",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "remaining",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "currency",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "resetsAt",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "observedAt",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "maxConcurrent",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "listsModels",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelOffer",
            "kind": "LinkedField",
            "name": "offers",
            "plural": true,
            "selections": [
              (v3/*:: as any*/),
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "efforts",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unverifiedEfforts",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "thinkingSwitch",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "takesTools",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "takesImages",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "makesImages",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "described",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unknownModelEfforts",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelKeeper",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          (v15/*:: as any*/),
          (v16/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelKeeperPosition",
            "kind": "LinkedField",
            "name": "next",
            "plural": false,
            "selections": (v17/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelKeeperPosition",
            "kind": "LinkedField",
            "name": "nextAfter",
            "plural": true,
            "selections": (v17/*:: as any*/),
            "storageKey": null
          },
          (v13/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelSkip",
            "kind": "LinkedField",
            "name": "skipped",
            "plural": true,
            "selections": [
              (v15/*:: as any*/),
              (v11/*:: as any*/),
              (v5/*:: as any*/),
              (v8/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelLastAnswer",
            "kind": "LinkedField",
            "name": "lastAnswered",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "runtimeId",
                "storageKey": null
              },
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v7/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelJob",
        "kind": "LinkedField",
        "name": "jobs",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "description",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "required",
            "storageKey": null
          },
          (v6/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "maxOutputTokens",
            "storageKey": null
          },
          (v16/*:: as any*/),
          (v10/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "lacks",
            "storageKey": null
          },
          (v12/*:: as any*/),
          (v13/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelMediaSeat",
        "kind": "LinkedField",
        "name": "media",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "seat",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelStep",
            "kind": "LinkedField",
            "name": "step",
            "plural": false,
            "selections": (v9/*:: as any*/),
            "storageKey": null
          },
          (v12/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "ModelPick",
            "kind": "LinkedField",
            "name": "picked",
            "plural": false,
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ModelPatch",
        "kind": "LinkedField",
        "name": "patches",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          },
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "orders",
            "storageKey": null
          },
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "modelsScreenQuery",
    "selections": (v18/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "modelsScreenQuery",
    "selections": (v18/*:: as any*/)
  },
  "params": {
    "cacheID": "2ba7039cbcc9280fd91f8714e722488b",
    "id": "7bc6c61472344697dd3ee65174ca76e4fd68978f3fa13701ff1607240c443d2c",
    "metadata": {},
    "name": "modelsScreenQuery",
    "operationKind": "query",
    "text": "query modelsScreenQuery {\n  modelSettings {\n    generatedAt\n    revision\n    running\n    changedRevision\n    refusal\n    contextCap\n    defaultOrder\n    spareOrder\n    orders {\n      name\n      contextLimit\n      window\n      steps {\n        service\n        model\n        effort\n        thinking\n        ownAccounts\n        request {\n          key\n          valueJson\n        }\n        window\n        calls {\n          account\n          enabled\n          standing {\n            state\n            cause\n            until {\n              at\n              by\n            }\n          }\n        }\n        refusal\n      }\n      answersNow {\n        step\n        account\n      }\n      resumesAt\n      spareUnreached\n      takesSpare\n      goesOnToSpare\n    }\n    services {\n      name\n      label\n      kind\n      start\n      undecided\n      accounts {\n        name\n        label\n        place\n        enabled\n        billing\n        login\n        loginCommand\n        sameLoginAs\n        scopeId\n        routeRevision\n        standing {\n          state\n          cause\n          until {\n            at\n            by\n          }\n        }\n        accountFactNotedAt\n        usage {\n          window\n          minutes\n          label\n          usedFraction\n          remaining\n          currency\n          resetsAt\n          observedAt\n        }\n        maxConcurrent\n        listsModels\n      }\n      offers {\n        model\n        window\n        efforts\n        unverifiedEfforts\n        thinkingSwitch\n        takesTools\n        takesImages\n        makesImages\n        described\n      }\n      unknownModelEfforts\n    }\n    keepers {\n      name\n      order\n      followsDefault\n      next {\n        order\n        step\n        account\n      }\n      nextAfter {\n        order\n        step\n        account\n      }\n      resumesAt\n      skipped {\n        order\n        step\n        account\n        standing {\n          state\n          cause\n          until {\n            at\n            by\n          }\n        }\n      }\n      lastAnswered {\n        runtimeId\n        model\n        effort\n        at\n      }\n    }\n    jobs {\n      name\n      description\n      required\n      enabled\n      maxOutputTokens\n      followsDefault\n      steps {\n        service\n        model\n        effort\n        thinking\n        ownAccounts\n        request {\n          key\n          valueJson\n        }\n        window\n        calls {\n          account\n          enabled\n          standing {\n            state\n            cause\n            until {\n              at\n              by\n            }\n          }\n        }\n        refusal\n      }\n      lacks\n      answersNow {\n        step\n        account\n      }\n      resumesAt\n    }\n    media {\n      seat\n      step {\n        service\n        model\n        effort\n        thinking\n        ownAccounts\n        request {\n          key\n          valueJson\n        }\n        window\n        calls {\n          account\n          enabled\n          standing {\n            state\n            cause\n            until {\n              at\n              by\n            }\n          }\n        }\n        refusal\n      }\n      answersNow {\n        step\n        account\n      }\n      picked {\n        model\n        effort\n        account\n      }\n    }\n    patches {\n      id\n      name\n      orders\n      followsDefault\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "1c4becf27396be0ca90e4f51993780aa";

export default node;
