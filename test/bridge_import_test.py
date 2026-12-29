"""Regression test for the bridge's recovery-module import.

``run`` also imports the ``outcomes.escalate`` function at module scope. A
plain local ``import escalate`` shadows that function for the entire Python
function, so a later adaptive retry raises ``'module' object is not callable``.
Keep the module
import explicitly aliased and leave the function name available.
"""
import ast
import unittest
from pathlib import Path


class BridgeImports(unittest.TestCase):
    def test_recovery_module_import_does_not_shadow_outcome_function(self):
        source = Path(__file__).resolve().parents[1] / "bridge.py"
        tree = ast.parse(source.read_text())
        run = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == "run")
        imports = [node for node in ast.walk(run) if isinstance(node, ast.Import)]
        escalation = [alias for node in imports for alias in node.names if alias.name == "escalate"]
        self.assertTrue(escalation)
        self.assertEqual(escalation[0].asname, "escalation_record")
        self.assertFalse(any(alias.asname is None for alias in escalation))

