-- Regression test for gh-111: perform_sync (behind sync_annotations and
-- sync_settings) was the one provider:sync call path that did not cap
-- conflict retries -- see issue_98_extractor_push_conflict_bound_spec.lua.
describe("issue #111: perform_sync bounds its conflict retries", function()
    local remote, utils, test_utils, annotations, real_sync_callback

    setup(function()
        require("commonrequire")
        package.path = "plugins/AnnotationSync.koplugin/?.lua;" .. package.path
        test_utils = require("spec/unit/test_utils")
        remote = require("remote")
        utils = require("utils")
        annotations = require("annotations")
        real_sync_callback = annotations.sync_callback
    end)

    teardown(function()
        annotations.sync_callback = real_sync_callback
    end)

    local function run(sync_fn)
        local state = { calls = 0 }
        local widget = {
            ui = { cloudstorage = test_utils.persistent_conflict_provider(state, 1000) },
            settings = { sync_server = { type = "webdav", address = "http://mock", url = "/" } },
        }
        local json_path = os.tmpname()
        local f = io.open(json_path, "w")
        f:write("{}")
        f:close()

        local old_show_msg = utils.show_msg
        local shown = {}
        utils.show_msg = function(msg) table.insert(shown, msg) end

        sync_fn(widget, json_path)

        utils.show_msg = old_show_msg
        os.remove(json_path)
        os.remove(json_path .. ".temp")
        os.remove(json_path .. ".sync")
        return state.calls, table.concat(shown, " | ")
    end

    local function assert_bounded(calls, shown)
        assert.is_true(calls <= 6, "expected at most 6 attempts, got " .. calls)
        assert.is_truthy(shown:lower():find("conflict"), "expected a conflict message, got: " .. shown)
    end

    it("sync_annotations gives up after a bounded number of attempts", function()
        annotations.sync_callback = function() return true, {} end
        local calls, shown = run(function(widget, json_path)
            remote.sync_annotations(widget, { file = "book.epub" }, json_path, nil, true)
        end)
        assert_bounded(calls, shown)
    end)

    it("sync_settings gives up after a bounded number of attempts", function()
        local calls, shown = run(function(widget, json_path)
            remote.sync_settings(widget, json_path)
        end)
        assert_bounded(calls, shown)
    end)
end)
