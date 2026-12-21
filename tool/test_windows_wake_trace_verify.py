import unittest

from windows_wake_trace_verify import verify_trace


def trace(second):
    first = b"wake=1 posted=1 pump=0 visible=unknown dart=0 frame=0 phase=idle"
    return first + b"\r\n" + second + b"\r\n"


class TraceChecks(unittest.TestCase):
    def test_exact_scenarios(self):
        verify_trace(trace(b"wake=1 posted=1 pump=1 visible=visible dart=1 frame=1 phase=idle"), "responsive")
        verify_trace(trace(b"wake=1 posted=1 pump=1 visible=hidden dart=0 frame=0 phase=idle"), "hidden")
        verify_trace(trace(b"wake=1 posted=1 pump=0 visible=visible dart=0 frame=0 phase=dispatch"), "blocked")

    def test_never_accepts_incomplete_or_unexpected_output(self):
        valid = trace(b"wake=1 posted=1 pump=1 visible=visible dart=1 frame=1 phase=idle")
        for value in (valid[:-2], valid + b"extra\r\n", valid.replace(b"phase=idle", b"phase=unknown"), b"x" * 513):
            with self.subTest(value=value), self.assertRaises(ValueError):
                verify_trace(value, "responsive")

    def test_does_not_confuse_blocked_or_hidden_with_responsive(self):
        blocked = trace(b"wake=1 posted=1 pump=0 visible=visible dart=0 frame=0 phase=dispatch")
        hidden = trace(b"wake=1 posted=1 pump=1 visible=hidden dart=0 frame=0 phase=idle")
        for value in (blocked, hidden):
            with self.assertRaises(ValueError):
                verify_trace(value, "responsive")


if __name__ == "__main__":
    unittest.main()
