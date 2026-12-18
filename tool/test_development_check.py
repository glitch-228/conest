import unittest

from tool.development_check import CONTROLLER, SHARD, SMOKE, select


class DevelopmentCheckTest(unittest.TestCase):
    def test_nested_provider_and_changed_test_run_once(self):
        test = "test/transfer/file_providers/email_object_io_test.dart"
        source = "lib/src/transfer/file_providers/email_object_io.dart"
        available = {SMOKE, test}
        self.assertEqual(select({source}, available), sorted(available))
        self.assertEqual(select({source, test, SMOKE}, available), sorted(available))

    def test_case_files_use_runnable_entrypoints(self):
        files = {
            "lib/src/messenger_controller.dart",
            "test/g9_receipt_recovery_cases.dart",
            "test/xmpp_controller_cases.dart",
            "test/media_sanitizer_followup_cases.dart",
            SHARD + "05_cases.dart",
            SHARD + "05.dart",
            CONTROLLER,
        }
        expected = {
            SMOKE, SHARD + "01.dart", SHARD + "05.dart",
            "test/media_sanitizer_test.dart", "test/g9_receipt_recovery_test.dart",
        }
        self.assertEqual(select(files, expected | {CONTROLLER}), sorted(expected))

    def test_cable_link_cases_select_only_the_second_shard(self):
        cases = "test/cable_links_controller_cases.dart"
        expected = {SMOKE, SHARD + "02.dart"}
        available = expected | {CONTROLLER, SHARD + "01.dart"}
        self.assertEqual(select({cases}, available), sorted(expected))
        self.assertEqual(select({cases, CONTROLLER}, available), sorted(expected))

    def test_policy_and_serving_select_integration_tests(self):
        expected = {
            SMOKE, SHARD + "05.dart", SHARD + "06.dart", SHARD + "10.dart",
            "test/own_device_sync_policy_test.dart",
        }
        files = {
            "lib/src/transfer/own_device_serve_gate.dart",
            "lib/src/transfer/own_device_sync_policy.dart",
        }
        self.assertEqual(select(files, expected), sorted(expected))

    def test_chat_list_and_contact_scaling_select_shard_five(self):
        expected = {SMOKE, SHARD + "05.dart"}
        for path in ["test/contact_scaling_cases.dart", "lib/src/chat_list_index.dart"]:
            self.assertEqual(select({path}, expected), sorted(expected))

    def test_manifest_and_deleted_tests_keep_smoke(self):
        self.assertEqual(select({"test/gone_test.dart"}, {SMOKE}), [SMOKE])
        self.assertEqual(select(set(), {SMOKE}), [SMOKE])

    def test_unmapped_case_cannot_silently_pass(self):
        with self.assertRaises(SystemExit):
            select({"test/new_cases.dart"}, {SMOKE})
        with self.assertRaises(SystemExit):
            select(set(), set())

    def test_shared_controller_only_falls_back_to_aggregator(self):
        self.assertEqual(select({CONTROLLER}, {SMOKE, CONTROLLER}), sorted([SMOKE, CONTROLLER]))
