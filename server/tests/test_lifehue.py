import unittest


class LifeHueTests(unittest.TestCase):
    def test_everything_taken_from_life_mcp_is_still_there(self):
        from lights import lifehue

        for name in lifehue.__all__:
            self.assertTrue(hasattr(lifehue, name), name)
        self.assertEqual(set(lifehue.SCRIPTS), {"schedule", "wake_up", "go_to_sleep", "timer"})
        self.assertEqual(len(lifehue.DAYS), 7)
