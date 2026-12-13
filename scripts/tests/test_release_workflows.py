"""Check the release handoff with the system Ruby YAML parser."""
import json
from pathlib import Path
import subprocess
import unittest


def jobs(name):
    path = Path(__file__).resolve().parents[2] / ".github/workflows" / f"{name}.yml"
    return json.loads(subprocess.check_output([
        "ruby", "-ryaml", "-rjson", "-e",
        'puts JSON.generate(YAML.safe_load(File.read(ARGV.first))["jobs"])', str(path)
    ]))


class ReleaseWorkflowTests(unittest.TestCase):
    def test_only_new_draft_triggers_checked_publication(self):
        release = jobs("release-me")
        steps = {step.get("id"): step for step in release["prepare"]["steps"]}
        self.assertIs(steps["draft"]["with"]["skip-github-pull-request"], True)
        self.assertEqual(steps["baseline"]["if"], "steps.draft.outputs.release_created != 'true'")
        auto = release["publish"]
        self.assertEqual(auto["needs"], "prepare")
        self.assertEqual(auto["if"], "needs.prepare.outputs.created == 'true'")
        self.assertEqual(auto["uses"], jobs("publish-swift-package")["release"]["uses"])
        self.assertIs(auto["with"]["publish"], True)
        for field, output in [("created", "release_created"), ("tag", "tag_name"), ("source_sha", "sha")]:
            self.assertEqual(release["prepare"]["outputs"][field], "${{ steps.draft.outputs." + output + " }}")
            if field != "created":
                self.assertEqual(auto["with"][field], "${{ needs.prepare.outputs." + field + " }}")
        self.assertIn("stage", jobs("swift-package-release")["publish"]["needs"])
