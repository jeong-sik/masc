/**
 * @generated SignedSource<<1378987fcdf3123991c8e18d4e45fab2>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type KeeperPortraitEyes = "BEAN" | "DOT" | "HAPPY" | "SLEEPY" | "SPARKLE" | "WINK" | "%future added value";
export type KeeperPortraitFlame = "AZURE" | "EMBER" | "GOLD" | "JADE" | "PINK" | "VIOLET" | "%future added value";
export type KeeperPortraitHornColour = "BLOSSOM" | "BONE" | "BRASS" | "CRIMSON" | "SOOT" | "%future added value";
export type KeeperPortraitHorns = "LONG" | "NUB" | "ONE" | "RAM" | "%future added value";
export type KeeperPortraitMouth = "FANG" | "FLAT" | "O" | "SMILE" | "W" | "%future added value";
export type KeeperPortraitStyle = "CLASSIC" | "GORE" | "GOTHIC" | "%future added value";
export type KeeperPortraitWax = "BUTTER" | "CHARCOAL" | "IVORY" | "LAVENDER" | "MINT" | "PEACH" | "ROSE" | "SKY" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type LookCandles_portrait$data = {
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
  readonly " $fragmentType": "LookCandles_portrait";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "LookCandles_portrait";
};
export type LookCandles_portrait$key = {
  readonly " $data"?: LookCandles_portrait$data;
  readonly " $fragmentSpreads": FragmentRefs<"LookCandles_portrait">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "LookCandles_portrait",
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
    }
  ],
  "type": "KeeperPortraitReading",
  "abstractKey": "__isKeeperPortraitReading"
};

(node as any).hash = "091c3ad4c23cd1d2ae372b80dbd005b3";

export default node;
