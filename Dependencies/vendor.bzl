"""Build upstream sources in isolated repositories, leaving Git submodules clean."""

def _vendor_impl(ctx):
    src = ctx.workspace_root.get_child("Vendor").get_child(ctx.attr.library).get_child("Sources")
    if not src.exists:
        fail("Missing %s. Run git submodule update --init" % ctx.attr.library)
    ctx.watch_tree(src)
    result = ctx.execute(["/bin/cp", "-R", src, ctx.path("Sources")])
    if result.return_code:
        fail(result.stderr)
    for patch in ctx.attr.patches:
        ctx.patch(patch, strip = 1)
    ctx.symlink(ctx.path(ctx.attr.build_file), "BUILD.bazel")

vendor = repository_rule(
    implementation = _vendor_impl,
    attrs = {
        "library": attr.string(mandatory = True),
        "patches": attr.label_list(allow_files = True),
        "build_file": attr.label(mandatory = True, allow_single_file = True),
    },
    local = True,
)
