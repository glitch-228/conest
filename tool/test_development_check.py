import unittest
from unittest.mock import patch
from types import SimpleNamespace

from tool.development_check import CONTROLLER, SHARD, SMOKE, needs_native, run_tests, select


class DevelopmentCheckTest(unittest.TestCase):
    def test_native_requirement_tracks_selected_entrypoints(self):
        self.assertFalse(needs_native([SMOKE, SHARD + '05.dart']))
        self.assertTrue(needs_native([SMOKE, SHARD + '02.dart']))
        self.assertTrue(needs_native([SMOKE, CONTROLLER]))

    def test_native_environment_is_scoped_and_all_suites_run(self):
        suites = [SMOKE, SHARD + '02.dart', SHARD + '05.dart']
        with patch('tool.development_check.subprocess.run') as run:
            run.return_value = SimpleNamespace(returncode=0)
            run_tests(suites, '/candidate/libconest_native.so')
        self.assertEqual(run.call_count, 2)
        ordinary, native = run.call_args_list
        self.assertEqual(ordinary.args[0][3:], [SMOKE, SHARD + '05.dart'])
        self.assertNotIn('CONEST_NATIVE_LIBRARY', ordinary.kwargs['env'])
        self.assertEqual(native.args[0][3:], [SHARD + '02.dart'])
        self.assertEqual(native.kwargs['env']['CONEST_NATIVE_LIBRARY'], '/candidate/libconest_native.so')

    def test_non_native_runs_once_and_failures_do_not_skip_other_group(self):
        with patch('tool.development_check.subprocess.run') as run:
            run_tests([SMOKE], '/candidate/libconest_native.so')
            run.assert_called_once_with(['flutter', 'test', '--no-pub', SMOKE], check=True)
        with patch('tool.development_check.subprocess.run') as run:
            run.side_effect = [SimpleNamespace(returncode=1), SimpleNamespace(returncode=0)]
            with self.assertRaises(SystemExit):
                run_tests([SMOKE, CONTROLLER], '/candidate/libconest_native.so')
            self.assertEqual(run.call_count, 2)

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

    def test_beam_and_discord_cases_use_the_first_shard_once(self):
        beam = "test/beam_note_controller_cases.dart"
        discord = "test/discord_controller_cases.dart"
        expected = {SMOKE, SHARD + "01.dart"}
        available = expected | {CONTROLLER, SHARD + "02.dart"}
        for changed in [{beam}, {discord}, {beam, discord, CONTROLLER}]:
            with self.subTest(changed=changed):
                self.assertEqual(select(changed, available), sorted(expected))
        with self.assertRaises(SystemExit):
            select({beam}, available - {SHARD + "01.dart"})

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
        for path in ["test/contact_scaling_cases.dart", "test/large_history_benchmark_cases.dart",
                     "lib/src/chat_list_index.dart"]:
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
