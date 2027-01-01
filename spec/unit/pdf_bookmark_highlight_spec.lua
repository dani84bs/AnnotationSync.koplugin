describe("PDF bookmarks and highlights in the same document", function()
    local annotations_mod

    setup(function()
        require("commonrequire")
        local plugin_path = "plugins/AnnotationSync.koplugin/?.lua"
        package.path = plugin_path .. ";" .. package.path

        annotations_mod = require("annotations")
    end)

    -- Same contract as koptinterface:comparePositions: 1 if pos2 is after pos1,
    -- -1 if before, 0 if same. Like the real one, it only accepts position tables.
    local mock_doc = {
        comparePositions = function(self, pos1, pos2)
            if pos1.page ~= pos2.page then
                return pos1.page < pos2.page and 1 or -1
            end
            if pos1.y == pos2.y then return 0 end
            return pos1.y < pos2.y and 1 or -1
        end
    }

    local function bookmark(page)
        return { page = page, datetime = "2026-01-01 00:00:00" }
    end

    local function highlight(page, y)
        return {
            page = page,
            pos0 = { page = page, x = 10, y = y },
            pos1 = { page = page, x = 90, y = y + 5 },
            drawer = "lighten",
            datetime = "2026-01-01 00:00:00",
        }
    end

    -- Fresh entries on every call: find_deleted changes them in place.
    local function document_annotations()
        return { highlight(1, 10), bookmark(2), highlight(2, 10), highlight(2, 40), bookmark(4), highlight(5, 10) }
    end

    local function deleted_keys(map)
        local keys = {}
        for key, ann in pairs(map) do
            if ann.deleted then table.insert(keys, key) end
        end
        table.sort(keys)
        return keys
    end

    it("marks nothing deleted when nothing changed", function()
        local local_map = annotations_mod.list_to_map(document_annotations())
        local last_sync_map = annotations_mod.list_to_map(document_annotations())

        annotations_mod.get_deleted_annotations(local_map, last_sync_map, mock_doc)

        assert.are.same({}, deleted_keys(local_map))
    end)

    it("marks only the annotation that was removed", function()
        for removed = 1, #document_annotations() do
            local list = document_annotations()
            local removed_key = annotations_mod.annotation_key(table.remove(list, removed))
            local local_map = annotations_mod.list_to_map(list)
            local last_sync_map = annotations_mod.list_to_map(document_annotations())

            annotations_mod.get_deleted_annotations(local_map, last_sync_map, mock_doc)

            assert.are.same({ removed_key }, deleted_keys(local_map))
        end
    end)

    it("orders a bookmark before the highlights on its page and after earlier pages", function()
        local map = annotations_mod.list_to_map(document_annotations())
        local pages = {}
        for _, key in ipairs(annotations_mod.sort_keys_by_position(map, mock_doc)) do
            table.insert(pages, (map[key].pos0 and "h" or "b") .. map[key].page)
        end

        assert.are.same({ "h1", "b2", "h2", "h2", "b4", "h5" }, pages)
    end)

    describe("with a highlight spanning several pages", function()
        local function spanning_highlight(first_page, last_page)
            local ann = highlight(first_page, 90)
            ann.pos1 = { page = last_page, x = 90, y = 10 }
            return ann
        end

        local function spanning_annotations()
            return { spanning_highlight(1, 3), bookmark(2), bookmark(3), highlight(3, 40), bookmark(4) }
        end

        it("marks nothing deleted when nothing changed", function()
            local local_map = annotations_mod.list_to_map(spanning_annotations())
            local last_sync_map = annotations_mod.list_to_map(spanning_annotations())

            annotations_mod.get_deleted_annotations(local_map, last_sync_map, mock_doc)

            assert.are.same({}, deleted_keys(local_map))
        end)

        it("marks only the annotation that was removed", function()
            for removed = 1, #spanning_annotations() do
                local list = spanning_annotations()
                local removed_key = annotations_mod.annotation_key(table.remove(list, removed))
                local local_map = annotations_mod.list_to_map(list)
                local last_sync_map = annotations_mod.list_to_map(spanning_annotations())

                annotations_mod.get_deleted_annotations(local_map, last_sync_map, mock_doc)

                assert.are.same({ removed_key }, deleted_keys(local_map))
            end
        end)

        it("still matches the spanning highlight after discarding an entry sorted behind it", function()
            local local_map = annotations_mod.list_to_map({ spanning_highlight(1, 3), bookmark(2), bookmark(3) })
            -- highlight(3, 2) lies inside the spanning highlight, so it must survive.
            local last_sync_map = annotations_mod.list_to_map({ bookmark(3), highlight(3, 2) })

            annotations_mod.get_deleted_annotations(local_map, last_sync_map, mock_doc)

            assert.are.same({}, deleted_keys(local_map))
        end)
    end)
end)
