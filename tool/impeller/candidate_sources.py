"""Compose the current Impeller candidate from the pinned Flutter tree."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent
BASE = json.loads((ROOT / "experimental/combined-r5/manifest.json").read_bytes())
OVERLAYS = (
    "gaussian",
    "downsample-kernel",
    "regional",
    "vulkan-state",
    "render-target-retention",
    "gpu-identification",
    "region-ownership-test",
)
VARIANT = "general-v2"
V5_EXPERIMENTS = {
    "gaussian-overwrite": ("gaussian-full-overwrite",),
    "gaussian-pass-cache": ("gaussian-full-overwrite", "shared-render-pass"),
    "gaussian-pass-cache-fixed": ("gaussian-full-overwrite", "shared-render-pass",
                                   "render-pass-load-correctness"),
    "gaussian-overwrite-unorm": ("gaussian-full-overwrite", "shared-render-pass",
                                 "render-pass-load-correctness", "framebuffer-attachment-identity",
                                 "render-pass-load-dependency", "gaussian-overwrite-unorm"),
    "msaa-resolve-deferred": ("gaussian-full-overwrite", "shared-render-pass",
                              "render-pass-load-correctness", "msaa-lazy-resolve",
                              "framebuffer-attachment-identity", "render-pass-load-dependency"),
    "paired-shader": ("downsample-paired-rows",),
    "gaussian-paired": ("downsample-paired-rows", "gaussian-full-overwrite"),
    "gaussian-four": ("downsample-paired-rows", "gaussian-full-overwrite", "downsample-four-rows"),
    "root-pass-cache": ("shared-render-pass",),
    "descriptor-cursor": ("descriptor-pool-cursor",),
}
V5_EXPERIMENTS["msaa-resolve-deferred-unorm"] = (
    *V5_EXPERIMENTS["msaa-resolve-deferred"], "gaussian-overwrite-unorm",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-mipmap"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm"], "vulkan-mipmap-write-dependency",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-mipmap"],
    "downsample-paired-rows", "downsample-four-rows",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-backend-reference"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four"],
    "backend-selector-lab",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-backend-reference-observer"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-backend-reference"],
    "gles-profile-observer-lab",
    "gles-profile-observer-default-samples",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-clip-strip"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four"],
    "rounded-clip-complement-strip", "rounded-clip-complement-numeric-guard",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-retained-mask"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four"],
    "retained-pure-mask-filter",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-retained-mask-lossless"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-retained-mask"],
    "retained-pure-mask-lossless-input",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-deferred-spatial"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four"],
    "deferred-spatial-segment",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-deferred-spatial-gaussian"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-deferred-spatial"],
    "deferred-spatial-gaussian",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-deferred-spatial-groups"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-deferred-spatial-gaussian"],
    "deferred-spatial-variable",
    "deferred-spatial-planner-trace",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-deferred-spatial-effective"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-deferred-spatial-groups"],
    "deferred-spatial-effective-compression",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-idle-root-submit"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four"],
    "startup-idle-root-submit",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four"],
    "initial-root-occlusion",
    "initial-root-occlusion-exact-opacity",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion-text-guard"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion"],
    "initial-root-occlusion-text-shadow-guard",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion-text-cache-proof"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion-text-guard"],
    "initial-root-occlusion-text-shadow-cache-state",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion-text-cache-proof-sweep"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion-text-cache-proof"],
    "initial-root-occlusion-sweep",
)
V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion-text-cache-proof-sweep-overlap"] = (
    *V5_EXPERIMENTS["gaussian-overwrite-unorm-four-initial-root-occlusion-text-cache-proof-sweep"],
    "initial-root-occlusion-overlap-strips",
)
VARIANTS = ("general-v1", "general-v2", "architecture-v3", "architecture-v4", "architecture-v5",
            "cache-prefix", "cache-prefix-iter", *V5_EXPERIMENTS)
STATE_AND_RESOURCE_PATCHES = (
    "state-only-vulkan",
    "render-target-retention",
    "gpu-identification",
    "fixes/descriptor-allocation",
    "fixes/render-target-allocation",
    "fixes/gradient-tile-mode",
)


def source_identity(mode, variant=VARIANT):
    if variant not in VARIANTS or mode not in ("profile", "release"):
        raise ValueError("Unknown native candidate or build mode")
    regional = variant == "general-v1"
    inputs = OVERLAYS if regional else STATE_AND_RESOURCE_PATCHES
    order = list(BASE[mode + "PatchOrder"]) if regional else []
    order.extend(f"experimental/general/{name}.patch" for name in inputs)
    parent = "architecture-v5" if variant in V5_EXPERIMENTS else variant
    if parent in ("architecture-v3", "architecture-v4", "architecture-v5"):
        order.append("experimental/architecture/gaussian-command-recording.patch")
    if variant in ("cache-prefix", "cache-prefix-iter"):
        order.append("experimental/architecture/render-target-cache-prefix.patch")
    if variant == "cache-prefix-iter":
        order.append("experimental/architecture/render-target-cache-iterator.patch")
    if parent in ("architecture-v4", "architecture-v5"):
        order.append("experimental/architecture/runtime-snapshot-attachments.patch")
    if parent == "architecture-v5":
        order.append("experimental/architecture/sampled-pass-dependencies.patch")
        order.append("experimental/architecture/onscreen-playground-test.patch")
    if variant in V5_EXPERIMENTS:
        order.extend(f"experimental/architecture/{patch}.patch" for patch in V5_EXPERIMENTS[variant])
    hashes = {}
    for name in order:
        digest = hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
        if name in BASE["patchSha256"] and digest != BASE["patchSha256"][name]:
            raise ValueError(f"Historical input has changed: {name}")
        hashes[name] = digest
    return {
        "frameworkRevision": BASE["frameworkRevision"],
        "engineRevision": BASE["engineRevision"],
        "variant": variant,
        "mode": mode,
        "abi": "arm64-v8a",
        "patchOrder": order,
        "patchSha256": hashes,
    }


def prepare(checkout, facts):
    def git(*args, env=None, **kwargs):
        return subprocess.run(
            ["git", "-C", str(checkout), *args], env=env, check=True, **kwargs
        )

    if git("rev-parse", "HEAD", capture_output=True).stdout.decode().strip() != facts["frameworkRevision"]:
        raise ValueError("Expected a Flutter checkout at the pinned revision")
    git("diff", "--cached", "--quiet", "HEAD")
    # Compose in a temporary index. No partly applied stack can reach the
    # build, even if a later patch fails or a destination file already exists.
    with tempfile.TemporaryDirectory() as temp:
        env = {**os.environ, "GIT_INDEX_FILE": str(Path(temp, "index"))}
        git("read-tree", "HEAD", env=env)
        original = "HEAD"
        # The historical single-patch checkout is also a reproducible starting
        # tree when the destination candidate contains no historical patches.
        baseline = "downsample-scissor.patch"
        if hashlib.sha256((ROOT / baseline).read_bytes()).hexdigest() != BASE["patchSha256"][baseline]:
            raise ValueError("Historical baseline patch has changed")
        git("apply", "--cached", str(ROOT / baseline), env=env)
        if matches_worktree(checkout, env):
            original = git("write-tree", env=env, capture_output=True).stdout.decode().strip()
        git("read-tree", "HEAD", env=env)
        for name in facts["patchOrder"]:
            git("apply", "--cached", str(ROOT / name), env=env)
        if matches_worktree(checkout, env):
            return
        if original == "HEAD":
            git("diff", "--quiet", "HEAD")
        patch = git("diff", "--cached", "--binary", original, env=env, capture_output=True).stdout
        git("apply", "--whitespace=nowarn", "-", input=patch)
        if not matches_worktree(checkout, env):
            raise ValueError("Resulting engine sources differ from the composed tree")


def matches_worktree(checkout, env):
    result = subprocess.run(
        ["git", "-C", str(checkout), "diff", "--quiet", "--no-ext-diff"],
        env=env,
    )
    if result.returncode > 1:
        result.check_returncode()
    return result.returncode == 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("profile", "release"))
    parser.add_argument("--variant", choices=VARIANTS, default=VARIANT)
    parser.add_argument("--prepare", type=Path, metavar="FLUTTER_CHECKOUT")
    args = parser.parse_args()
    identity = source_identity(args.mode, args.variant)
    if args.prepare:
        prepare(args.prepare.resolve(), identity)
    print(json.dumps(identity, indent=2))
