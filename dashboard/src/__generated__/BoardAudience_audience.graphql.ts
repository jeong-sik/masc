/**
 * @generated SignedSource<<0ee05bcfc24280b3cac4c5cf7abc4aa6>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardAudience_audience$data = {
  readonly __typename: "BoardAudienceBroadcast";
  readonly broadcast: boolean;
  readonly " $fragmentType": "BoardAudience_audience";
} | {
  readonly __typename: "BoardAudienceTargets";
  readonly targets: ReadonlyArray<string>;
  readonly " $fragmentType": "BoardAudience_audience";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "BoardAudience_audience";
};
export type BoardAudience_audience$key = {
  readonly " $data"?: BoardAudience_audience$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardAudience_audience">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardAudience_audience",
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
  "type": "BoardAudience",
  "abstractKey": "__isBoardAudience"
};

(node as any).hash = "5d99a02bfbf006c68bd508553db24a04";

export default node;
