import unittest
from unittest.mock import patch

import publish


class PublishTests(unittest.TestCase):
    def setUp(self):
        self.manifest = {"version": "1.0.0", "persist": "userdata",
                         "architecture": {"64bit": {"hash": "old"}}}

    def test_update_and_retry(self):
        for _ in range(2):
            publish.update_manifest(self.manifest, "v1.0.1", "new")
        self.assertEqual(self.manifest["persist"], "userdata")
        arch = self.manifest["architecture"]["64bit"]
        self.assertEqual(arch["hash"], "new")
        self.assertEqual(arch["extract_dir"], "FlowLens-1.0.1-windows-x64")
        self.assertTrue(arch["url"].endswith("/v1.0.1/FlowLens-1.0.1-windows-x64.zip"))

    def test_reject_downgrade_or_replacement(self):
        for tag in ("v0.9.9", "v1.0.0"):
            with self.assertRaises(ValueError):
                publish.update_manifest(self.manifest, tag, "different")

    def test_reject_incomplete_and_preview(self):
        for preview in (False, True):
            with self.assertRaises(ValueError):
                publish.check_assets(dict(tagName="v1.0.0", isPrerelease=preview,
                                          assets=[]), "v1.0.0")

    def test_publish_then_retry(self):
        with patch("sys.argv", ["publish.py", "v1.0.1"]), patch.object(
                publish, "gh", side_effect=['{"isDraft":true}', '', '{"isDraft":false}']
        ) as gh, patch.object(publish, "check_assets", return_value="sha"), patch.object(
                publish, "latest", side_effect=["v1.0.0", "v1.0.1", "v1.0.1"]
        ), patch.object(publish, "read_bucket"), patch.object(publish, "sync") as sync:
            publish.main()
            publish.main()
            self.assertEqual(sum(c.args[1] == "edit" for c in gh.call_args_list), 1)
            self.assertEqual(sync.call_count, 2)
            sync.assert_called_with("v1.0.1", "sha")
