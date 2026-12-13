describe("sync success is reported only after the upload is confirmed", function()
    local remote, test_utils, annotations, UIManager, SyncService
    local originals = {}

    setup(function()
        require("commonrequire")
        package.path = "plugins/AnnotationSync.koplugin/?.lua;" .. package.path
        test_utils = require("spec/unit/test_utils")
        UIManager = require("ui/uimanager")
        remote = require("remote")
        annotations = require("annotations")
        SyncService = require("apps/cloudstorage/syncservice")
        originals = {
            sync_callback = annotations.sync_callback,
            settings_callback = remote._sync_settings_callback,
            progress_callback = remote._sync_progress_callback,
            run_in_background = remote._run_in_background,
            syncservice_sync = SyncService.sync,
            next_tick = UIManager.nextTick,
            schedule_in = UIManager.scheduleIn,
        }
    end)

    after_each(function()
        annotations.sync_callback = originals.sync_callback
        remote._sync_settings_callback = originals.settings_callback
        remote._sync_progress_callback = originals.progress_callback
        remote._run_in_background = originals.run_in_background
        SyncService.sync = originals.syncservice_sync
        UIManager.nextTick = originals.next_tick
        UIManager.scheduleIn = originals.schedule_in
    end)

    local function write(path, content)
        local f = io.open(path, "w")
        f:write(content)
        f:close()
    end

    -- Mirrors Cloud:sync's merge -> upload -> retry-on-412 loop.
    local function upload_loop(json_path, sync_cb, uploads)
        for attempt = 1, 1000 do
            write(json_path .. ".temp", "{}")
            local ok, accepted = pcall(sync_cb, json_path, json_path .. ".sync", json_path .. ".temp")
            if not ok or not accepted then return end
            local code = uploads[math.min(attempt, #uploads)]
            if code ~= 412 then
                test_utils.confirmed_upload(json_path, code >= 200 and code < 300)
                return
            end
        end
    end

    local providers = {
        async = function(uploads)
            return { sync = function(_, _, json_path, sync_cb)
                UIManager:nextTick(function() upload_loop(json_path, sync_cb, uploads) end)
            end }
        end,
        synchronous = function(uploads)
            return { sync = function(_, _, json_path, sync_cb)
                upload_loop(json_path, sync_cb, uploads)
            end }
        end,
    }

    local calls = {
        sync_annotations = function(widget, json_path, on_complete)
            remote.sync_annotations(widget, { file = "book.epub" }, json_path, on_complete, true)
        end,
        sync_settings = function(widget, json_path, on_complete)
            remote.sync_settings(widget, json_path, on_complete)
        end,
        push_progress = function(widget, json_path, on_complete)
            remote.push_progress(widget, json_path, on_complete)
        end,
    }

    -- The background push always runs SyncService.sync in a child, so it
    -- only exists in the synchronous shape; the child runs inline here.
    local function push_progress_bg(widget, json_path, on_complete)
        remote._run_in_background = function(task, on_done) on_done(task(), false) end
        SyncService.sync = function(...) return widget.ui.cloudstorage.sync(nil, ...) end
        remote.push_progress_bg(widget, json_path, on_complete)
    end

    local function run(call, provider, uploads, merge_raises)
        local widget = {
            ui = { cloudstorage = provider(uploads) },
            settings = { sync_server = { type = "webdav", address = "http://mock", url = "/" } },
        }
        local json_path = os.tmpname()
        write(json_path, "{}")
        local merges = 0
        local function merge()
            if merge_raises then error("merge failed") end
            merges = merges + 1
            return true, { merge = merges }
        end
        annotations.sync_callback = merge
        remote._sync_settings_callback = merge
        remote._sync_progress_callback = merge
        local results = {}
        local queue = {}
        UIManager.nextTick = function(_, fn) table.insert(queue, fn) end
        UIManager.scheduleIn = function() end
        call(widget, json_path, function(success, payload)
            table.insert(results, { success, payload })
        end)
        while #queue > 0 do table.remove(queue, 1)() end
        os.remove(json_path)
        os.remove(json_path .. ".temp")
        os.remove(json_path .. ".sync")
        return results
    end

    local function describe_contract(name, call, provider)
        describe(name, function()
            it("reports failure once when the upload returns 500", function()
                local results = run(call, provider, { 500 })
                assert.are.same({ { false } }, results)
            end)

            it("reports failure once when 412 persists past the retry bound", function()
                local results = run(call, provider, { 412 })
                assert.are.same({ { false } }, results)
            end)

            it("reports failure once when the merge raises", function()
                local results = run(call, provider, { 200 }, true)
                assert.are.same({ { false } }, results)
            end)

            it("reports success once on a first-try 2xx", function()
                local results = run(call, provider, { 200 })
                assert.are.equal(1, #results)
                assert.is_true(results[1][1])
            end)

            it("reports success once, with the uploaded attempt's merge, after 412 then 2xx", function()
                local results = run(call, provider, { 412, 200 })
                assert.are.equal(1, #results)
                assert.is_true(results[1][1])
                if results[1][2] ~= nil then
                    assert.are.equal(2, results[1][2].merge)
                end
            end)
        end)
    end

    for provider_name, provider in pairs(providers) do
        for call_name, call in pairs(calls) do
            describe_contract(call_name .. " via " .. provider_name .. " provider", call, provider)
        end
    end
    describe_contract("push_progress_bg via synchronous provider", push_progress_bg, providers.synchronous)
end)
