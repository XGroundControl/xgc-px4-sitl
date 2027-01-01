#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
"""Offline release-contract and negative-control checks for PX4 SITL 1.14."""
import json
import re
import runpy
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / ".xgc2/scripts"
MANIFEST = ROOT / "manifest"

EXPECTED_CELLS = [
    ("focal", "amd64", "ubuntu-24.04"),
    ("focal", "arm64", "ubuntu-24.04-arm"),
    ("noble", "amd64", "ubuntu-24.04"),
]
FOCAL_PX4_SHA256 = "655119ca03d0440189d9bfb795535f7f34c1039a94f1d6eaa3e805b1a09995fb"
FOCAL_RT_DEB_SHA256 = "0f14760abbe977bfbc745e4f8facef0f67d48c00630c6c133973fadc8081d15f"
FOCAL_GZ_DEB_SHA256 = "caf38f1e559fffbeb596ed19e25cdee56eab8fd38d99d058e5c074428500fea5"
KEYRING_SHA256 = "8dfe063f8ac11b6d2b224a86abb4f7fa3da2e3ccc95a27d57279313f532c8510"
SDK_AMD64_SHA256 = "1b71ca1952066926f90c06360b4960948056a7789f1f31b64e83a3262e08eacb"


def descriptor_path():
    paths = [p for p in (ROOT / ".xgc2/product.yml", ROOT / ".xgc2/release.yml") if p.is_file()]
    if len(paths) != 1:
        raise AssertionError(f"expected exactly one product/release descriptor, got {paths}")
    return paths[0]


def workflow_dir():
    for candidate in (ROOT / ".github/workflows", ROOT / ".xgc2/release/workflows"):
        if candidate.is_dir():
            return candidate
    raise AssertionError("workflow directory missing")


def field(text, key):
    match = re.search(r"^" + re.escape(key) + r": +([^ \n]+)$", text, re.M)
    if not match:
        raise AssertionError(f"missing key {key}")
    return match.group(1)


class ThreeCellMetadataAndWorkflowTests(unittest.TestCase):
    def test_descriptor_and_runtime_manifest_lock_three_cells(self):
        meta = descriptor_path().read_text(encoding="utf-8")
        runtime = (MANIFEST / "px4_runtime.yaml").read_text(encoding="utf-8")
        version = field(meta, "version")
        self.assertEqual(version, field(runtime, "debian_version"))
        self.assertRegex(version, r"^1\.14\.4-(29|[3-9][0-9]+)$")
        self.assertIn("  distribution: focal,noble\n  distribution_architectures:\n    noble: [amd64]\n", meta)
        self.assertIn(f"    focal: {version}~focal\n", meta)
        self.assertIn(f"    noble: {version}~noble\n", meta)
        self.assertNotIn("  requires:\n", meta)
        self.assertIn("  dependency_policy:\n    xgc-ros-noetic: rebuild\n    xgc-ros-noetic-gazebo-ros-pkgs: verify\n", meta)
        self.assertIn("  - bc\n", meta)
        self.assertNotIn("1.14.4-26", meta)

    def test_workflows_cover_exact_three_cells_without_noble_arm64(self):
        wdir = workflow_dir()
        for name in ("ci.yml", "release.yml"):
            text = (wdir / name).read_text(encoding="utf-8")
            cells = re.findall(
                r"-\s+distribution:\s+(\S+)\s*\n\s+arch:\s+(\S+)\s*\n\s+runner:\s+(\S+)",
                text,
            )
            self.assertEqual(cells, EXPECTED_CELLS, f"{name} matrix mismatch")
            self.assertIn("python3 -IB .xgc2/tests/check_distribution.py", text)
            self.assertIn("python3 -IB .xgc2/tests/test_release_contract.py", text)
            self.assertIn("xgc-px4-sitl-114-${{ matrix.distribution }}-${{ matrix.arch }}", text)
            self.assertNotIn("noble\n            arch: arm64", text)
        gate = (wdir / "ci-bootstrap-gate.yml").read_text(encoding="utf-8")
        self.assertIn("XGroundControl/xgc-ci-actions/.github/workflows/reusable-check-ci-bootstrap.yml@", gate)

    def test_readme_documents_focal_and_noble_scope(self):
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        self.assertIn("Ubuntu 20.04", readme)
        self.assertIn("Ubuntu 24.04", readme)
        self.assertIn("amd64", readme)
        self.assertIn("arm64", readme)
        self.assertIn("Iris", readme)
        self.assertIn("Standard VTOL", readme)
        self.assertIn("sudo apt install ros-noetic-xgc-px4-sitl-1-14 ros-noetic-xgc-gazebo-sim-px4-1-14", readme)


class FocalLoaderAndAssetContractTests(unittest.TestCase):
    def test_focal_loader_positive_and_negative_rules(self):
        loader = runpy.run_path(str(SCRIPTS / "focal_loader.py"))
        deploy = loader["deployment"]
        prefix = loader["PREFIX"]
        self.assertTrue((SCRIPTS / "lib/deployment-rpath.cmake").is_file())

        self.assertEqual(deploy("px4", "amd64", [("RUNPATH", prefix + "/external/Install/lib")]), "")
        self.assertEqual(deploy("px4", "arm64", [("RUNPATH", prefix + "/external/Install/lib")]), "")

        for arch, triple in (("amd64", "x86_64-linux-gnu"), ("arm64", "aarch64-linux-gnu")):
            sys_dir = f"/usr/lib/{triple}/gazebo-11/plugins"
            build = prefix + "/build_gazebo-classic"
            self.assertEqual(deploy("libOpticalFlow.so", arch, [("RUNPATH", sys_dir + ":")]), sys_dir)
            self.assertEqual(
                deploy(
                    "libgazebo_opticalflow_plugin.so",
                    arch,
                    [("RUNPATH", f"{sys_dir}:{build}:{build}/OpticalFlow:/opt/ros/noetic/lib:")],
                ),
                f"$ORIGIN:{sys_dir}:/opt/ros/noetic/lib",
            )
            self.assertEqual(
                deploy(
                    "libgazebo_motor_model.so",
                    arch,
                    [("RUNPATH", f"{sys_dir}:{build}:/opt/ros/noetic/lib:")],
                ),
                f"$ORIGIN:{sys_dir}:/opt/ros/noetic/lib",
            )

        bad_cases = [
            ("px4", "amd64", [("RPATH", prefix + "/external/Install/lib")]),
            ("px4", "amd64", [("RUNPATH", "/tmp/bad")]),
            ("px4", "amd64", []),
            ("px4", "riscv64", [("RUNPATH", prefix + "/external/Install/lib")]),
            ("libunreviewed.so", "amd64", [("RUNPATH", "/usr/lib/x86_64-linux-gnu/gazebo-11/plugins")]),
            ("libgazebo_motor_model.so", "amd64", [("RUNPATH", "/usr/lib/x86_64-linux-gnu/gazebo-11/plugins::/opt/ros/noetic/lib")]),
        ]
        for name, arch, paths in bad_cases:
            with self.subTest(name=name, arch=arch, paths=paths):
                with self.assertRaises(ValueError):
                    deploy(name, arch, paths)

    def test_mesh_headers_and_405_asset_inventory(self):
        cleanup = json.loads((MANIFEST / "mesh-cleanup.json").read_text(encoding="utf-8"))
        self.assertEqual(len(cleanup), 2)
        self.assertEqual(
            {row["path"] for row in cleanup},
            {"models/depth_camera/meshes/hokuyo_convex.stl", "models/stereo_camera/meshes/hokuyo_convex.stl"},
        )
        lines = (MANIFEST / "model-files.sha256").read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(lines), 405)
        digest_map = dict(line.split("  ", 1)[::-1] for line in lines)
        self.assertEqual(len(digest_map), 405)
        for row in cleanup:
            self.assertEqual(digest_map[row["path"]], row["after"])
            self.assertTrue(row["after"].startswith("380be302"))
            self.assertEqual(row["bytes"], 7484)

        mesh_mod = runpy.run_path(str(SCRIPTS / "mesh_headers.py"))
        with self.assertRaises(ValueError):
            mesh_mod["clean"](b"bad" * 10, cleanup[0])
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(ValueError):
                mesh_mod["process"](Path(tmp).resolve())

    def test_model_scope_and_asset_guard_rejections(self):
        scope_doc = json.loads((MANIFEST / "model-scope.json").read_text(encoding="utf-8"))
        plugins_doc = json.loads((MANIFEST / "plugins.json").read_text(encoding="utf-8"))
        self.assertEqual(len(plugins_doc["focal"]), 40)
        self.assertEqual(len(plugins_doc["noble"]), 14)
        self.assertEqual(len(scope_doc["focal"]["missing"]), 86)
        self.assertEqual(len(scope_doc["noble"]["missing"]), 86)
        self.assertEqual(sum(not v for v in scope_doc["focal"]["missing"].values()), 84)
        self.assertEqual(sum(not v for v in scope_doc["noble"]["missing"].values()), 51)
        for model in ("iris", "standard_vtol"):
            self.assertEqual(scope_doc["focal"]["missing"][model], [])
            self.assertEqual(scope_doc["noble"]["missing"][model], [])
        self.assertTrue(scope_doc["noble"]["missing"]["boat"])
        self.assertTrue(scope_doc["noble"]["missing"]["plane"])

        scope_mod = runpy.run_path(str(SCRIPTS / "model_scope.py"))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "models").mkdir()
            (root / "worlds").mkdir()
            with self.assertRaises(ValueError):
                scope_mod["verify_asset_set"](root)
            (root / "models/evil").symlink_to(root / "worlds")
            with self.assertRaises(ValueError):
                scope_mod["verify_asset_set"](root)


class NobleFailClosedAndZeroRosRebuildTests(unittest.TestCase):
    def test_builder_and_runtime_probe_fail_closed_while_unissued(self):
        builder = runpy.run_path(str(SCRIPTS / "noble/builder.py"))
        spec = json.loads((MANIFEST / "noble-builder.json").read_text(encoding="utf-8"))
        self.assertEqual(spec["architecture"], "amd64")
        if spec["image"] is None:
            with self.assertRaises(ValueError):
                builder["reference"](spec)
        focal_pub = re.search(
            r"^docker_image: (ghcr\.io/[a-z0-9-]+)/",
            (MANIFEST / "px4_runtime.yaml").read_text(encoding="utf-8"),
            re.M,
        ).group(1)
        good_imgs = (
            f"{focal_pub}/xgc-images/xgc-build-noble-simulation:1.0.1@sha256:" + ("a" * 64),
            "ghcr.io/xgroundcontrol/xgc-images/xgc-build-noble-simulation:1.0.1@sha256:" + ("a" * 64),
        )
        self.assertEqual(builder["IMAGE"], "xgc-images/xgc-build-noble-simulation:1.0.1")
        for good_img in good_imgs:
            self.assertEqual(builder["reference"]({"architecture": "amd64", "image": good_img}), good_img)
        for bad in (
            {"architecture": "arm64", "image": good_imgs[0]},
            {"architecture": "arm64", "image": good_imgs[1]},
            {"architecture": "amd64", "image": "ghcr.io/other/xgc-images/xgc-build-noble-simulation:1.0.1@sha256:" + ("a" * 64)},
            {"architecture": "amd64", "image": f"{focal_pub}/xgc-images/xgc-build-noble-simulation:1.0.1"},
            {"architecture": "amd64", "image": "ghcr.io/xgroundcontrol/xgc-images/xgc-build-noble-simulation:1.0.1"},
            {"architecture": "amd64", "image": "ghcr.io/xgroundcontrol/xgc-images/xgc-build-noble-simulation:0.9.9@sha256:" + ("a" * 64)},
        ):
            with self.assertRaises(ValueError):
                builder["reference"](bad)

        probe = runpy.run_path(str(SCRIPTS / "noble/verified_runtime_probe.py"))
        pspec = json.loads((MANIFEST / "noble-verification.json").read_text(encoding="utf-8"))
        self.assertEqual(pspec["package"], "ros-noetic-xgc-gazebo-ros-pkgs")
        self.assertEqual(pspec["suite"], "noble")
        self.assertEqual(pspec["architecture"], "amd64")
        if pspec["sha256"] is None or pspec["size"] is None:
            with self.assertRaises(ValueError):
                probe["approved"](pspec)
        with self.assertRaises(ValueError):
            probe["approved"](dict(pspec, sha256="b" * 64, size=12345))
        sample_sha = "0123456789abcdef" * 4
        good_probe = dict(pspec, sha256=sample_sha, size=12345)
        self.assertEqual(probe["approved"](good_probe), (12345, sample_sha))
        stanza = (
            f"Package: {pspec['package']}\n"
            f"Version: {pspec['version']}\n"
            f"Architecture: amd64\n"
            f"Filename: pool/noble/main/r/{pspec['package']}/{pspec['package']}_{pspec['version']}_amd64.deb\n"
            f"Size: 12345\n"
            f"SHA256: {sample_sha}\n"
        ).encode("utf-8")
        self.assertEqual(
            probe["select"](stanza, good_probe)[1],
            f"{pspec['package']}_{pspec['version']}_amd64.deb",
        )
        with self.assertRaises(ValueError):
            probe["select"](stanza.replace(b"12345", b"99999"), good_probe)

    def test_focal_26_input_verifier_and_loader_cmake_pins(self):
        vfi = runpy.run_path(str(SCRIPTS / "noble/verified_focal_inputs.py"))
        self.assertEqual(vfi["ORIGIN"], "https://apt.xgroundcontrol.com")
        self.assertEqual(vfi["VERSION"], "1.14.4-26")
        self.assertEqual(vfi["KEY_SHA256"], KEYRING_SHA256)
        self.assertEqual(vfi["PAIR"]["ros-noetic-xgc-px4-sitl-1-14"][2], FOCAL_RT_DEB_SHA256)
        self.assertEqual(vfi["PAIR"]["ros-noetic-xgc-gazebo-sim-px4-1-14"][2], FOCAL_GZ_DEB_SHA256)

        cmake_txt = (SCRIPTS / "noble/clean-runtime-loader.cmake").read_text(encoding="utf-8")
        self.assertIn(FOCAL_PX4_SHA256, cmake_txt)
        self.assertIn("/workspace/work/PX4-Autopilot/build/px4_sitl_default/external/Install/lib", cmake_txt)
        self.assertIn("file(RPATH_REMOVE FILE", cmake_txt)

    def test_packaging_scripts_enforce_bc_sdk_pin_and_offline_isolation(self):
        docker_sh = (SCRIPTS / "build_runtime_deb_in_docker.sh").read_text(encoding="utf-8")
        self.assertIn("focal:amd64|focal:arm64|noble:amd64)", docker_sh)
        self.assertNotIn("noble:arm64", docker_sh)

        install_sh = (SCRIPTS / "install_published_inputs.sh").read_text(encoding="utf-8")
        self.assertIn("xgc-ros-noetic=1.0.1-3~noble", install_sh)
        self.assertIn(SDK_AMD64_SHA256, install_sh)
        self.assertGreaterEqual(install_sh.count("--network none"), 2)

        build_deb = (SCRIPTS / "build_deb.sh").read_text(encoding="utf-8")
        self.assertIn('"bc, libc6, libstdc++6, libgcc-s1 | libgcc1"', build_deb)
        self.assertIn("mesh_headers.py", build_deb)
        self.assertIn("focal_loader.py", build_deb)
        self.assertIn("model_scope.py", build_deb)

        noble_sh = (SCRIPTS / "noble/build-noble-px4-sitl-114.sh").read_text(encoding="utf-8")
        self.assertIn("clean-runtime-loader.cmake", noble_sh)
        self.assertIn("--extra bc", noble_sh)
        self.assertIn("mesh_headers.py", noble_sh)
        self.assertIn("model_scope.py", noble_sh)
        self.assertIn("DEBIAN/md5sums", noble_sh)

        verify_sh = (SCRIPTS / "noble/verify_noble_runtime.sh").read_text(encoding="utf-8")
        self.assertIn("check_installed_sitl_notices", verify_sh)
        self.assertIn("check_px4_runtime.sh", verify_sh)
        self.assertIn("PX4_SIM_SPEED_FACTOR=2", verify_sh)
        self.assertIn("readelf -W -d", verify_sh)

        product_apt = (SCRIPTS / "product-apt.sh").read_text(encoding="utf-8")
        self.assertIn(KEYRING_SHA256, product_apt)

        for script in SCRIPTS.rglob("*.sh"):
            raw = script.read_text(encoding="utf-8")
            for line in raw.splitlines():
                if not line.lstrip().startswith("#"):
                    self.assertNotIn("--ignore-missing-info", line, f"forbidden flag in {script}")


def assert_isolated_from_px4_112_and_fs150(meta_text, runtime_text, workflow_texts, scope_doc, readme_text):
    """Hard user constraint (#770): FS150 stays on PX4 1.12.3; -114 never touches 1.12 or routes FS150."""
    if field(meta_text, "id") != "xgc-px4-sitl-114":
        raise ValueError("product id drifted off xgc-px4-sitl-114")
    if "  ref: v1.14-noetic\n" not in meta_text:
        raise ValueError("release ref drifted off v1.14-noetic")
    if field(runtime_text, "px4_tag") != "v1.14.4":
        raise ValueError("runtime manifest drifted off v1.14.4")
    if field(runtime_text, "runtime_ros_package") != "px4_sitl_1_14":
        raise ValueError("runtime ROS package drifted off px4_sitl_1_14")
    if field(runtime_text, "gazebo_ros_package") != "gazebo_sim_px4_1_14":
        raise ValueError("gazebo ROS package drifted off gazebo_sim_px4_1_14")

    forbidden = re.compile(r"(fs150|v1\.12|px4[-_]sitl[-_]1[-_]?12|gazebo[-_]sim[-_]px4[-_]1[-_]12|1\.12\.3)", re.I)
    for label, text in [
        ("descriptor", meta_text),
        ("px4_runtime.yaml", runtime_text),
        ("README.md", readme_text),
        *workflow_texts,
    ]:
        if forbidden.search(text):
            raise ValueError(f"forbidden 1.12/FS150 reference in {label}")
    for suite, row in scope_doc.items():
        for model in row.get("missing", {}):
            if forbidden.search(model):
                raise ValueError(f"forbidden FS150 model routed into {suite} scope: {model}")


class IsolationFromPx4112AndFs150Tests(unittest.TestCase):
    def test_candidate_is_strictly_isolated_from_112_and_fs150(self):
        meta = descriptor_path().read_text(encoding="utf-8")
        runtime = (MANIFEST / "px4_runtime.yaml").read_text(encoding="utf-8")
        wdir = workflow_dir()
        wfs = [(p.name, p.read_text(encoding="utf-8")) for p in sorted(wdir.glob("*.yml"))]
        scope = json.loads((MANIFEST / "model-scope.json").read_text(encoding="utf-8"))
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        assert_isolated_from_px4_112_and_fs150(meta, runtime, wfs, scope, readme)

        # Verify every packaged script and manifest is free of FS150 or 1.12 routing
        forbidden = re.compile(r"(fs150|v1\.12|px4[-_]sitl[-_]1[-_]?12|gazebo[-_]sim[-_]px4[-_]1[-_]12|1\.12\.3)", re.I)
        for path in sorted(ROOT.rglob("*")):
            if not path.is_file() or path == Path(__file__).resolve():
                continue
            rel = path.relative_to(ROOT).as_posix()
            data = path.read_text(encoding="utf-8", errors="ignore")
            self.assertIsNone(forbidden.search(data), f"unexpected 1.12/FS150 hit in {rel}")

    def test_negative_rejections_for_fs150_or_112_misrouting(self):
        meta = descriptor_path().read_text(encoding="utf-8")
        runtime = (MANIFEST / "px4_runtime.yaml").read_text(encoding="utf-8")
        wdir = workflow_dir()
        wfs = [(p.name, p.read_text(encoding="utf-8")) for p in sorted(wdir.glob("*.yml"))]
        scope = json.loads((MANIFEST / "model-scope.json").read_text(encoding="utf-8"))
        readme = (ROOT / "README.md").read_text(encoding="utf-8")

        bad_meta_fs150_req = meta.replace(
            "  dependency_policy:\n", "  requires:\n  - xgc-gazebo-classic-fs150-sitl\n  dependency_policy:\n"
        )
        bad_meta_112_ref = meta.replace("  ref: v1.14-noetic\n", "  ref: v1.12-noetic\n")
        bad_meta_112_pkg = meta.replace("ros-noetic-xgc-px4-sitl-1-14", "ros-noetic-xgc-px4-sitl-1-12")
        bad_runtime_112 = runtime.replace("px4_tag: v1.14.4", "px4_tag: v1.12.3")
        bad_scope_fs150 = json.loads(json.dumps(scope))
        bad_scope_fs150["noble"]["missing"]["fs150"] = []
        bad_wf_112 = [("ci.yml", wfs[0][1].replace("v1.14-noetic", "v1.12-noetic"))]

        for label, args in [
            ("fs150-in-requires", (bad_meta_fs150_req, runtime, wfs, scope, readme)),
            ("rewrite-112-ref", (bad_meta_112_ref, runtime, wfs, scope, readme)),
            ("rewrite-112-pkg", (bad_meta_112_pkg, runtime, wfs, scope, readme)),
            ("rewrite-112-tag", (meta, bad_runtime_112, wfs, scope, readme)),
            ("fs150-in-model-scope", (meta, runtime, wfs, bad_scope_fs150, readme)),
            ("rewrite-112-workflow", (meta, runtime, bad_wf_112, scope, readme)),
        ]:
            with self.subTest(case=label):
                with self.assertRaises(ValueError):
                    assert_isolated_from_px4_112_and_fs150(*args)


if __name__ == "__main__":
    unittest.main()
