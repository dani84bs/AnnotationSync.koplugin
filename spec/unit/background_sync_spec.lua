describe("Background Sync Behavior", function()
    local SyncService, UIManager, Trapper, ffiutil
    local remote, json, test_utils
    local test_data_dir = os.getenv("PWD") .. "/test_bg_sync_tmp"
    local old_getDataDir
    local real_run_in_background

    setup(function()
        require("commonrequire")
        local plugin_path = "plugins/AnnotationSync.koplugin/?.lua"
        package.path = plugin_path .. ";" .. package.path

        SyncService = require("apps/cloudstorage/syncservice")
        UIManager = require("ui/uimanager")
        Trapper = require("ui/trapper")
        ffiutil = require("ffi/util")
        json = require("json")

        test_utils = require("spec/unit/test_utils")
        remote = require("remote")
        real_run_in_background = remote._run_in_background

        old_getDataDir = test_utils.setup_test_env(test_data_dir)

        G_reader_settings:saveSetting("cloud_download_dir", "http://mock-server")
        G_reader_settings:saveSetting("cloud_server_object", json.encode({url="http://mock-server", type="webdav"}))
    end)

    teardown(function()
        remote._run_in_background = real_run_in_background
        test_utils.teardown_test_env(test_data_dir, old_getDataDir)
        package.loaded["remote"] = nil
    end)

    local mock_widget
    local background_runs
    local json_path = test_data_dir .. "/dummy.json"

    before_each(function()
        local f = io.open(json_path, "w")
        f:write("{}")
        f:close()
        -- Run the background task inline: forking is covered by its own test below.
        background_runs = 0
        remote._run_in_background = function(task, on_done)
            background_runs = background_runs + 1
            on_done(task(), false)
        end

        -- Mock Trapper
        Trapper.wrap = spy.new(function(this, func)
            func()
        end)
        Trapper.dismissableRunInSubprocess = spy.new(function(this, func)
            return true, func()
        end)

        -- Mock SyncService
        SyncService.sync = spy.new(function(server, local_path, callback, upload_only)
            return test_utils.confirmed_upload(local_path, callback(local_path, local_path, local_path))
        end)

        -- Mock UIManager:show to detect notifications
        UIManager.show = spy.new(function() end)

        mock_widget = {
            ui = {
                cloudstorage = {
                    sync = spy.new(function(self, server, file_path, sync_cb, is_silent)
                        return test_utils.confirmed_upload(file_path, sync_cb(file_path, file_path, file_path))
                    end)
                }
            },
            settings = {
                sync_server = { url = "http://mock-server", type = "webdav" },
                progress_sync_background = true,
            }
        }
    end)

    it("push_progress_bg runs the push in a background subprocess", function()
        local on_complete_called = false
        remote.push_progress_bg(mock_widget, json_path, function(success)
            on_complete_called = true
            assert.is_true(success)
        end)

        assert.are.equal(1, background_runs)
        assert.spy(SyncService.sync).was_called(1)
        assert.is_true(on_complete_called)
    end)

    it("push_progress_bg does not trap input while syncing", function()
        remote.push_progress_bg(mock_widget, json_path, function() end)

        assert.spy(Trapper.wrap).was_not_called()
        assert.spy(Trapper.dismissableRunInSubprocess).was_not_called()
    end)

    it("push_progress_bg uses SyncService in the child, not the deferred cloudstorage sync", function()
        -- cloudstorage.koplugin's Cloud:sync defers its work to UIManager:nextTick,
        -- which never runs in a subprocess without a UI loop.
        remote.push_progress_bg(mock_widget, json_path, function() end)

        assert.spy(SyncService.sync).was_called(1)
        assert.spy(mock_widget.ui.cloudstorage.sync).was_not_called()
    end)

    it("push_progress_bg pushes in-process when no synchronous backend handles the server", function()
        mock_widget.settings.sync_server = { url = "/", type = "ftp" }

        local on_complete_called = false
        remote.push_progress_bg(mock_widget, json_path, function(success)
            on_complete_called = true
            assert.is_true(success)
        end)

        assert.are.equal(0, background_runs)
        assert.spy(mock_widget.ui.cloudstorage.sync).was_called(1)
        assert.is_true(on_complete_called)
    end)

    it("push_progress_bg fails silently (no UI) on error", function()
        -- Simulate sync failure
        SyncService.sync = function(server, local_path, callback, upload_only)
            return false
        end

        local on_complete_called = false
        remote.push_progress_bg(mock_widget, json_path, function(success)
            on_complete_called = true
            assert.is_false(success)
        end)

        assert.is_true(on_complete_called)
        -- Verify no InfoMessage was shown
        assert.spy(UIManager.show).was_not_called()
    end)

    describe("background_push_enabled", function()
        local linux = { os = "Linux", is_android = false }
        local android = { os = "Linux", is_android = true }
        local macos = { os = "OSX", is_android = false }

        it("defaults to on for Linux", function()
            assert.is_true(remote.background_push_enabled(nil, linux))
        end)

        it("defaults to on for Android", function()
            assert.is_true(remote.background_push_enabled(nil, android))
        end)

        it("defaults to off for macOS", function()
            assert.is_false(remote.background_push_enabled(nil, macos))
        end)

        it("honours an explicit opt-in on macOS", function()
            assert.is_true(remote.background_push_enabled(true, macos))
        end)

        it("honours an explicit opt-out on Linux and Android", function()
            assert.is_false(remote.background_push_enabled(false, linux))
            assert.is_false(remote.background_push_enabled(false, android))
        end)
    end)

    it("pull_progress remains synchronous and does NOT use Trapper", function()
        remote.pull_progress(mock_widget, json_path, function(success)
            assert.is_true(success)
        end)

        assert.spy(Trapper.wrap).was_not_called()
    end)

    it("sync_annotations remains synchronous and does NOT use Trapper", function()
        -- Mock annotations.sync_callback
        local annotations = require("annotations")
        local old_sync_callback = annotations.sync_callback
        annotations.sync_callback = function() return true, {} end

        remote.sync_annotations(mock_widget, {}, json_path, function(success)
            assert.is_true(success)
        end)

        assert.spy(Trapper.wrap).was_not_called()
        annotations.sync_callback = old_sync_callback
    end)

    it("push_progress_bg pushes in-process when background push is turned off", function()
        mock_widget.settings.progress_sync_background = false

        local result
        remote.push_progress_bg(mock_widget, json_path, function(success)
            result = success
        end)

        assert.are.equal(0, background_runs)
        assert.spy(mock_widget.ui.cloudstorage.sync).was_called(1)
        assert.is_true(result)
    end)

    it("push_progress_bg retries in-process once when the child crashes", function()
        remote._run_in_background = function(task, on_done)
            on_done(nil, false)
        end

        local results = {}
        remote.push_progress_bg(mock_widget, json_path, function(success)
            table.insert(results, success)
        end)

        assert.spy(mock_widget.ui.cloudstorage.sync).was_called(1)
        assert.are.same({ true }, results)
    end)

    it("push_progress_bg does not retry in-process after a timeout", function()
        remote._run_in_background = function(task, on_done)
            on_done(nil, true)
        end

        local results = {}
        remote.push_progress_bg(mock_widget, json_path, function(success)
            table.insert(results, success)
        end)

        assert.spy(mock_widget.ui.cloudstorage.sync).was_not_called()
        assert.are.same({ false }, results)
    end)

    it("push_progress_bg does not retry in-process when the child's push failed", function()
        remote._run_in_background = function(task, on_done)
            on_done("failed", false)
        end

        local results = {}
        remote.push_progress_bg(mock_widget, json_path, function(success)
            table.insert(results, success)
        end)

        assert.spy(mock_widget.ui.cloudstorage.sync).was_not_called()
        assert.are.same({ false }, results)
    end)

    describe("on Android", function()
        local Device
        local old_is_android

        before_each(function()
            Device = require("device")
            old_is_android = Device.isAndroid
            Device.isAndroid = function() return true end
        end)

        after_each(function()
            Device.isAndroid = old_is_android
        end)

        it("push_progress_bg does not retry in-process when the child crashes", function()
            remote._run_in_background = function(task, on_done)
                on_done(nil, false)
            end

            local results = {}
            remote.push_progress_bg(mock_widget, json_path, function(success)
                table.insert(results, success)
            end)

            assert.spy(mock_widget.ui.cloudstorage.sync).was_not_called()
            assert.are.same({ false }, results)
        end)

        it("push_progress_bg never queries connectivity in the child", function()
            local NetworkMgr = require("ui/network/manager")
            local originals = {
                isConnected = NetworkMgr.isConnected,
                isOnline = NetworkMgr.isOnline,
                willRerunWhenConnected = NetworkMgr.willRerunWhenConnected,
                willRerunWhenOnline = NetworkMgr.willRerunWhenOnline,
            }
            finally(function()
                for name, original in pairs(originals) do
                    NetworkMgr[name] = original
                end
            end)
            NetworkMgr.isConnected = spy.new(function() return true end)
            NetworkMgr.isOnline = spy.new(function() return true end)
            SyncService.sync = function(_, local_path, callback)
                if NetworkMgr:willRerunWhenConnected(function() end)
                    or NetworkMgr:willRerunWhenOnline(function() end) then
                    return
                end
                return test_utils.confirmed_upload(local_path, callback(local_path, local_path, local_path))
            end

            local result
            remote.push_progress_bg(mock_widget, json_path, function(success)
                result = success
            end)

            assert.is_true(result)
            assert.spy(NetworkMgr.isConnected).was_not_called()
            assert.spy(NetworkMgr.isOnline).was_not_called()
        end)
    end)

    -- Starts the real _run_in_background with UIManager:scheduleIn captured and
    -- returns a function that runs the captured poll by hand until done() holds.
    -- fastforward_ui_events() can't drive it: with no widget shown,
    -- UIManager:handleInput() quits and drops the task queue, rescheduled poll
    -- included.
    local function start_real_background(task, on_done, timeout)
        local scheduled = {}
        local old_scheduleIn = UIManager.scheduleIn
        UIManager.scheduleIn = function(_, _, fn) table.insert(scheduled, fn) end
        finally(function() UIManager.scheduleIn = old_scheduleIn end)

        real_run_in_background(task, on_done, timeout)

        local function run_scheduled()
            for _ = 1, #scheduled do
                table.remove(scheduled, 1)()
            end
        end
        local function run_until(done)
            local deadline = os.time() + 10
            while not done() and os.time() < deadline do
                ffiutil.usleep(100000)
                run_scheduled()
            end
        end
        return run_until, run_scheduled
    end

    it("_run_in_background returns without waiting for the child", function()
        local result
        local run_until = start_real_background(function()
            ffiutil.usleep(300000)
            return "ok"
        end, function(r)
            result = r
        end)

        -- The caller is not blocked: nothing has been reported yet.
        assert.is_nil(result)

        run_until(function() return result ~= nil end)
        assert.are.equal("ok", result)
    end)

    it("_run_in_background times out on elapsed time, not on how often it is polled", function()
        -- The e2e harness's fastforward_ui_events() fires every scheduled poll at once.
        local result, reported = nil, false
        local run_until, run_scheduled = start_real_background(function()
            ffiutil.usleep(1000000)
            return "ok"
        end, function(r)
            result, reported = r, true
        end)

        for _ = 1, 300 do
            if reported then break end
            run_scheduled()
        end
        assert.is_false(reported, "child was given up on before any real time passed")

        run_until(function() return reported end)
        assert.are.equal("ok", result)
    end)

    it("_run_in_background reports a raising task as a crash, not a timeout", function()
        local reported, result, timed_out = false
        local run_until = start_real_background(function()
            error("boom")
        end, function(r, t)
            reported, result, timed_out = true, r, t
        end)

        run_until(function() return reported end)
        assert.is_true(reported)
        assert.is_nil(result)
        assert.is_false(timed_out)
    end)

    it("_run_in_background reports a child killed on timeout as timed out", function()
        local reported, result, timed_out = false
        local run_until = start_real_background(function()
            ffiutil.usleep(5000000)
            return "ok"
        end, function(r, t)
            reported, result, timed_out = true, r, t
        end, 0.3)

        run_until(function() return reported end)
        assert.is_true(reported)
        assert.is_nil(result)
        assert.is_true(timed_out)
    end)

    it("_run_in_background does not keep the parent's listening sockets alive", function()
        -- e.g. HttpInspector's port must be re-bindable after a FileManager <-> ReaderUI
        -- switch even while a background push is still running.
        local socket = require("socket")
        local server = assert(socket.bind("127.0.0.1", 0))
        local _, port = server:getsockname()

        local result
        local run_until = start_real_background(function()
            ffiutil.usleep(2000000)
            return "ok"
        end, function(r)
            result = r
        end)
        ffiutil.usleep(200000) -- let the child start

        server:close()
        local rebound, err = socket.bind("127.0.0.1", port)
        assert.is_truthy(rebound, err)
        rebound:close()

        run_until(function() return result ~= nil end)
        assert.are.equal("ok", result)
    end)
end)
