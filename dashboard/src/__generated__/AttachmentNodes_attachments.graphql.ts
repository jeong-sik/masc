/**
 * @generated SignedSource<<b431d04ce675b49241681948b96601dc>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type AttachmentMediaKind = "AUDIO" | "DOCUMENT" | "IMAGE" | "VIDEO" | "%future added value";
export type AttachmentOrigin = "CONNECTOR_INBOUND" | "MODEL_GENERATED" | "TOOL_CAPTURE" | "USER_UPLOAD" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type AttachmentNodes_attachments$data = ReadonlyArray<{
  readonly __typename: "Attachment";
  readonly attachmentId: string;
  readonly bytes: number;
  readonly filename: string | null | undefined;
  readonly height: number | null | undefined;
  readonly kind: AttachmentMediaKind;
  readonly mimeType: string;
  readonly origin: AttachmentOrigin;
  readonly sha256: string;
  readonly url: string;
  readonly width: number | null | undefined;
  readonly " $fragmentType": "AttachmentNodes_attachments";
} | {
  readonly __typename: "AttachmentUnavailable";
  readonly attachmentId: string;
  readonly detail: string;
  readonly " $fragmentType": "AttachmentNodes_attachments";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "AttachmentNodes_attachments";
}>;
export type AttachmentNodes_attachments$key = ReadonlyArray<{
  readonly " $data"?: AttachmentNodes_attachments$data;
  readonly " $fragmentSpreads": FragmentRefs<"AttachmentNodes_attachments">;
}>;

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "attachmentId",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": {
    "plural": true
  },
  "name": "AttachmentNodes_attachments",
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
        (v0/*:: as any*/),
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
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "detail",
          "storageKey": null
        }
      ],
      "type": "AttachmentUnavailable",
      "abstractKey": null
    }
  ],
  "type": "AttachmentResult",
  "abstractKey": "__isAttachmentResult"
};
})();

(node as any).hash = "0a858307dbd5049428f2bf1e6d0a9482";

export default node;
