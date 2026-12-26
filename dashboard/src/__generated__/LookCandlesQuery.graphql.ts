/**
 * @generated SignedSource<<25ec774a324d2781442ce6319d53d07b>>
 * @relayHash 96d0a07c6238d43514cb22a9d49080c3
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f9301f18cc873250d0489d39eaf71d4ec3dafb18ac7642a6b93324372964f29f

import { ConcreteRequest } from 'relay-runtime';
export type KeeperPortraitEyes = "BEAN" | "DOT" | "HAPPY" | "SLEEPY" | "SPARKLE" | "WINK" | "%future added value";
export type KeeperPortraitFlame = "AZURE" | "EMBER" | "GOLD" | "JADE" | "PINK" | "VIOLET" | "%future added value";
export type KeeperPortraitHornColour = "BLOSSOM" | "BONE" | "BRASS" | "CRIMSON" | "SOOT" | "%future added value";
export type KeeperPortraitHorns = "LONG" | "NUB" | "ONE" | "RAM" | "%future added value";
export type KeeperPortraitMouth = "FANG" | "FLAT" | "O" | "SMILE" | "W" | "%future added value";
export type KeeperPortraitStyle = "CLASSIC" | "GORE" | "GOTHIC" | "%future added value";
export type KeeperPortraitWax = "BUTTER" | "CHARCOAL" | "IVORY" | "LAVENDER" | "MINT" | "PEACH" | "ROSE" | "SKY" | "%future added value";
export type LookCandlesQuery$variables = {
  offset?: number | null | undefined;
};
export type LookCandlesQuery$data = {
  readonly keepers: {
    readonly members: ReadonlyArray<{
      readonly name: string;
      readonly observation: {
        readonly __typename: "KeeperRosterDeclared";
        readonly portrait: {
          readonly __typename: "KeeperPortraitReady";
          readonly body: {
            readonly blush: boolean;
            readonly corner: number;
            readonly drips: ReadonlyArray<{
              readonly length: number;
              readonly width: number;
              readonly x: number;
            }>;
            readonly eyes: KeeperPortraitEyes;
            readonly flame: KeeperPortraitFlame;
            readonly flameLean: number;
            readonly flameSize: number;
            readonly halfHeight: number;
            readonly halfWidth: number;
            readonly hornColour: KeeperPortraitHornColour;
            readonly hornLength: number;
            readonly horns: KeeperPortraitHorns;
            readonly mouth: KeeperPortraitMouth;
            readonly twinFlame: boolean;
            readonly wax: KeeperPortraitWax;
          };
          readonly style: KeeperPortraitStyle;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
      } | {
        readonly __typename: "KeeperRosterReady";
        readonly portrait: {
          readonly __typename: "KeeperPortraitReady";
          readonly body: {
            readonly blush: boolean;
            readonly corner: number;
            readonly drips: ReadonlyArray<{
              readonly length: number;
              readonly width: number;
              readonly x: number;
            }>;
            readonly eyes: KeeperPortraitEyes;
            readonly flame: KeeperPortraitFlame;
            readonly flameLean: number;
            readonly flameSize: number;
            readonly halfHeight: number;
            readonly halfWidth: number;
            readonly hornColour: KeeperPortraitHornColour;
            readonly hornLength: number;
            readonly horns: KeeperPortraitHorns;
            readonly mouth: KeeperPortraitMouth;
            readonly twinFlame: boolean;
            readonly wax: KeeperPortraitWax;
          };
          readonly style: KeeperPortraitStyle;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
      } | {
        readonly __typename: "KeeperRosterUnreadable";
        readonly portrait: {
          readonly __typename: "KeeperPortraitReady";
          readonly body: {
            readonly blush: boolean;
            readonly corner: number;
            readonly drips: ReadonlyArray<{
              readonly length: number;
              readonly width: number;
              readonly x: number;
            }>;
            readonly eyes: KeeperPortraitEyes;
            readonly flame: KeeperPortraitFlame;
            readonly flameLean: number;
            readonly flameSize: number;
            readonly halfHeight: number;
            readonly halfWidth: number;
            readonly hornColour: KeeperPortraitHornColour;
            readonly hornLength: number;
            readonly horns: KeeperPortraitHorns;
            readonly mouth: KeeperPortraitMouth;
            readonly twinFlame: boolean;
            readonly wax: KeeperPortraitWax;
          };
          readonly style: KeeperPortraitStyle;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    }>;
    readonly nextOffset: number | null | undefined;
  };
};
export type LookCandlesQuery = {
  response: LookCandlesQuery$data;
  variables: LookCandlesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "offset"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "offset",
    "variableName": "offset"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "nextOffset",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v5 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "style",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "KeeperPortraitBody",
      "kind": "LinkedField",
      "name": "body",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "wax",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "halfWidth",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "halfHeight",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "corner",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperPortraitDrip",
          "kind": "LinkedField",
          "name": "drips",
          "plural": true,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "x",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "length",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "width",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "flame",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "flameSize",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "flameLean",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "twinFlame",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "horns",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "hornColour",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "hornLength",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "eyes",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "mouth",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "blush",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "KeeperPortraitReady",
  "abstractKey": null
},
v6 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "portrait",
    "plural": false,
    "selections": [
      (v4/*:: as any*/),
      (v5/*:: as any*/)
    ],
    "storageKey": null
  }
],
v7 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "portrait",
    "plural": false,
    "selections": [
      (v4/*:: as any*/),
      {
        "kind": "TypeDiscriminator",
        "abstractKey": "__isKeeperPortraitReading"
      },
      (v5/*:: as any*/)
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "LookCandlesQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "KeeperRosterPage",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "Keeper",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "observation",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": (v6/*:: as any*/),
                    "type": "KeeperRosterReady",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v6/*:: as any*/),
                    "type": "KeeperRosterDeclared",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v6/*:: as any*/),
                    "type": "KeeperRosterUnreadable",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "LookCandlesQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "KeeperRosterPage",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "Keeper",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "observation",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": (v7/*:: as any*/),
                    "type": "KeeperRosterReady",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v7/*:: as any*/),
                    "type": "KeeperRosterDeclared",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v7/*:: as any*/),
                    "type": "KeeperRosterUnreadable",
                    "abstractKey": null
                  }
                ],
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
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "96d0a07c6238d43514cb22a9d49080c3",
    "id": "f9301f18cc873250d0489d39eaf71d4ec3dafb18ac7642a6b93324372964f29f",
    "metadata": {},
    "name": "LookCandlesQuery",
    "operationKind": "query",
    "text": "query LookCandlesQuery(\n  $offset: Int\n) {\n  keepers(offset: $offset) {\n    nextOffset\n    members {\n      name\n      observation {\n        __typename\n        ... on KeeperRosterReady {\n          portrait {\n            __typename\n            __isKeeperPortraitReading: __typename\n            ... on KeeperPortraitReady {\n              style\n              body {\n                wax\n                halfWidth\n                halfHeight\n                corner\n                drips {\n                  x\n                  length\n                  width\n                }\n                flame\n                flameSize\n                flameLean\n                twinFlame\n                horns\n                hornColour\n                hornLength\n                eyes\n                mouth\n                blush\n              }\n            }\n          }\n        }\n        ... on KeeperRosterDeclared {\n          portrait {\n            __typename\n            __isKeeperPortraitReading: __typename\n            ... on KeeperPortraitReady {\n              style\n              body {\n                wax\n                halfWidth\n                halfHeight\n                corner\n                drips {\n                  x\n                  length\n                  width\n                }\n                flame\n                flameSize\n                flameLean\n                twinFlame\n                horns\n                hornColour\n                hornLength\n                eyes\n                mouth\n                blush\n              }\n            }\n          }\n        }\n        ... on KeeperRosterUnreadable {\n          portrait {\n            __typename\n            __isKeeperPortraitReading: __typename\n            ... on KeeperPortraitReady {\n              style\n              body {\n                wax\n                halfWidth\n                halfHeight\n                corner\n                drips {\n                  x\n                  length\n                  width\n                }\n                flame\n                flameSize\n                flameLean\n                twinFlame\n                horns\n                hornColour\n                hornLength\n                eyes\n                mouth\n                blush\n              }\n            }\n          }\n        }\n      }\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "07a0bb0eb69c6c679964c84a253c84d3";

export default node;
