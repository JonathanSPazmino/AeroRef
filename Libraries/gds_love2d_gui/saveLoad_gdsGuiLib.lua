-- Copyright (c) 2025-2026 Gateway Dynamic Software, LLC. All rights reserved.
--[[saveLoad.lua
	contains all code necessary to manage project data. save and load
	it uses open source software show.lua referenced below]]


function gdsGui_saveLoad_createProjectData ( arrDataLabels, arrData, dataTable, recordIDLocator, numIDRandomDigit)

   --[[takes a specially formated data table, checks if data labels and pieces
      count matched, checks if serial number exits, processes the data, organizes 
      data, creates timeStamps and a unique ID, and returns the same table for 
      further use]]
   local labelsCount = 0
   local dataPiecesCount = 0
   local recordIDLength = 20  -- GDS + 17 digits = 20 chars


   local isThereNilLabels = gdsGui_saveLoad_hasNilValues (arrDataLabels)
   local isThereNilDataPieces = gdsGui_saveLoad_hasNilValues (arrData)
   local isSameNumOfLabelsAndData = gdsGui_saveLoad_areSameSize (arrDataLabels, arrData)
   local gdsGui_saveLoad_isTableEmpty = gdsGui_saveLoad_isTableEmpty (dataTable)


   local doesTableContainInvalidRecords = gdsGui_saveLoad_hasInvalidIDs (dataTable, recordIDLocator, recordIDLength)

   if gdsGui_saveLoad_isTableEmpty == true or  (isSameNumOfLabelsAndData == true and doesTableContainInvalidRecords == false and isThereNilLabels == false and isThereNilDataPieces == false) then
      
      local newProjectData = {}
      local timestamp = string.sub(os.time(), 8, 11)

   	newProjectData["dateCreated"] = os.date("%Y/%m/%d")
      newProjectData["data"] = {}
      newProjectData["ID"] = gdsGui_saveLoad_createIdNumber (dataTable, recordIDLocator, numIDRandomDigit)

      for i=1, #arrDataLabels, 1 do
         newProjectData[arrDataLabels[i]] = arrData [i]
      end 

      return newProjectData
   else

      local errorMessage = "The data labels and data pieces count do NOT match, ref createNew ProjectData funciton and callbacks"

      return errorMessage
   end
end

function gdsGui_saveLoad_findIndexByID (searchT, recordIDLocator,recordId, idLength)
   --[[returns numerical index representing a table record index number]]
   local gdsGui_saveLoad_isTableEmpty = gdsGui_saveLoad_isTableEmpty (searchT)
   local doesTableContainInvalidRecords = gdsGui_saveLoad_hasInvalidIDs (searchT, recordIDLocator, idLength)
   local isThereNilIndex = gdsGui_saveLoad_hasNilValues (searchT)

   local indexMatch = false

   if gdsGui_saveLoad_isTableEmpty == false and doesTableContainInvalidRecords == false and isThereNilIndex == false then
      local foundRecord = {}
      for i=1, #searchT, 1 do
         if searchT[i]["ID"] == recordId then
            indexMatch = true
            return i
         end
      end
      if indexMatch==false then
         local notFoundMsg = "Could Not Find the provided record ID"
         return notFoundMsg
      end
   else 
      local prvdedTableIssue = "there is an issue with the provided table"
      return prvdedTableIssue
   end
end 

function gdsGui_saveLoad_getDataByIndex (t, indexNum, rtrnType)
   -- rtrnType Table or info 
   local tblResult = {}

   for i, prjt in ipairs (t) do
      if i == indexNum then

         tblResult = prjt
         if rtrnType == "info" then
            local strgResult = ""
            for j, data in pairs (tblResult) do

               if type (data) == "table" or type (data) == "boolean" then
                  strgResult = (strgResult .. j .. "=" .. type(data) .. "|")
               else
                  strgResult = (strgResult .. j .. "=" .. data  .. "|")
               end
               
            end
            return strgResult
         elseif rtrnType == "table" then
            return tblResult
         end
         
      end
   end
end

function gdsGui_saveLoad_hasNilValues (tableOrVariable)
   --[[ returns true if NIL values are found in table or variable]]
   local result = true 

   --checks if parameter if nil
   if tableOrVariable == nil then 
      return result
   else
      local parmtrType = type(tableOrVariable)
      if parmtrType == "table" then
         for i=1, #tableOrVariable, 1 do
            if tableOrVariable[i] == nil then
               return result
            end
         end
      end 
      result = false
      return   result
   end
end

function gdsGui_saveLoad_areSameSize (table1, table2)
   --[[ INFO: compares the number of variables in a single dimension array

      INPUT:
      table1: ------------Table--------------single dimensionErray
      table2: ------------Table--------------single dimensionErray

      OUTPUT:
      result--------------Boolean-------------representing equality btw 2 tables
   ]]

   local result = false

   if #table1 == #table2 then
      result = true
   end

   return result
end

function gdsGui_saveLoad_hasInvalidIDs (table, recordIDLocator, idLength)

   --[[ INFO: compares the number of variables in a single dimension array

      INPUT:
      table: ------------Table--------------table to be examined for valid records
      recordIDLocator ---STRING-------------THREE LETTER CODE, AVOID NIL, TST, NOR

      OUTPUT:
      result--------------Boolean-------------representing whether valid recs found
   ]]

   local result = false
   local invalidID = false

   for i, thisProject in ipairs (table) do

      for j, thisID in pairs (thisProject) do

         if j == "ID" then
            local s = thisID
            -- validate GDS format: GDS + 17 digits = 20 chars
            if not string.match(s, "^GDS%d%d%d%d%d%d%d%d%d%d%d%d%d%d%d%d%d$") then
               invalidID = true
            end
         end

      end

   end

   if invalidID == true then

      result = true

   end

   return result
end

function gdsGui_saveLoad_createIdNumber (recordsTable, recordIDLocator, numRandomDigits)

   --[[ INFO: creates a unique 10-character ID in the format GDS#####AZ
         where ##### is 5 random digits (00000-99999).
         Checks for duplicates and regenerates until unique.

         FORMAT:  GDS  +  17 digits  =  20 characters
         EXAMPLE: GDS73941028563719402

         INPUT:
         recordsTable: -----------Table--------------special formatted table
         recordIDLocator:---------String--------------field name holding the ID
         numRandomDigits:---------Number--------------reserved, fixed at 5

         OUTPUT:
         result-------------------String-------------10-char GDS ID
      ]]

   local result
   local iterate = true
   local numIteration = 0

   while iterate == true do

      iterate = false

      local digits = ""
      for i = 1, 17 do
         digits = digits .. math.random(0, 9)
      end
      local newSerialNumber = "GDS" .. digits

      local doesRecordExist = gdsGui_saveLoad_doesSerialExist(recordsTable, newSerialNumber)

      if doesRecordExist == true then
         numIteration = numIteration + 1
         iterate = true
         print("New ID was remade " .. numIteration .. "x due to collision")
      else
         result = newSerialNumber
      end

   end

   return result
end

function gdsGui_saveLoad_isTableEmpty (table)

   local result = false

   if #table == 0 then

      result = true

   end

   return result
end

function gdsGui_saveLoad_doesSerialExist (table, projectID)

   --[[ INFO: returns true or false depending if project id exits in
         provided table

      INPUT:
      recordTable: ------------Table--------------special formated table
      table={[1]={["ID" = ID ]}}

      OUTPUT:
      result--------------------boolean-----------if SN is found false else true

   ]]

   local result = false
   local savedProjects = table

   for i, project in ipairs (savedProjects) do

         
      for j, data in pairs (project)do
          -- print (project)
          --   print (projectID)
         if data == projectID then
            result = true

         end
      end
   end

   return result
end

function gdsGui_saveLoad_sortProjectsTable()

  local sortedTable = {}

  for i, tbls in pairs (globApp.projects) do

    table.insert (sortedTable, i)

  end

  table.sort (sortedTable)

  for i = 1, #sortedTable, 1 do

    for j, tbls in pairs (globApp.projects) do

      if j == i then

        sortedTable[i] = tbls

      end

    end 

  end

  globApp.projects = sortedTable
end

function gdsGui_saveLoad_sortDataTable (parTable)
   local preSortingData = parTable
   local sortedIndexes = {}
   --creates a table with indexes based on preSortingData table count
   for i=1, #parTable,1 do
      table.insert (sortedIndexes, i)
   end
   -- table.sort (sortedIndexes)

   local sortedTable = {}
   for i = 1, #sortedIndexes, 1 do
      for j, tbls in ipairs (preSortingData) do
         if j == i then
            sortedTable[i] = tbls
         end
      end 
   end

   return sortedTable
end

function gdsGui_saveLoad_saveProject (fileName, Data, SavingTag)
  --[[called from main.lua create new project button]]
	--[[fileName --------------string --------------------name of dataSavingFile
		Data-------------------Multiple-------------------any data type, preferebly table
		SavingTag--------------String---------------------name of variable or table for 												  lua code retrieval execution]]
	
  love.filesystem.write(fileName, table.show(Data, SavingTag))
end

-- Runs a saved Lua data file. A missing file is skipped; a damaged one (a
-- truncated write, say) is reported and skipped rather than crashing the app.
-- love.filesystem.load throws on a syntax error in some LÖVE versions and
-- returns nil, err in others, so both are caught. Returns true only if the
-- file existed and ran cleanly.
function gdsGui_saveLoad_loadFileContents (strFileName)
	if not love.filesystem.getInfo (strFileName) then return false end
	local okLoad, loadData, loadErr = pcall(love.filesystem.load, strFileName)
	if not okLoad or not loadData then
		gdsGui_generateConsoleMessage ("error", "could not parse " .. strFileName .. ": " .. tostring(okLoad and loadErr or loadData))
		return false
	end
	local okRun, runErr = pcall(loadData)
	if not okRun then
		gdsGui_generateConsoleMessage ("error", "could not run " .. strFileName .. ": " .. tostring(runErr))
		return false
	end
	return true
end

function gdsGui_saveLoad_updateProjectAvailability ()

  local availability = false

   if #globApp.projects >= 1 then

      availability = true

  end 

	globApp.projectAvailable = availability
end

function gdsGui_saveLoad_deleteProject (t, projectID)
   -- convert id to index number
   local deletingIndex = ""
   for i, prjt in ipairs (globApp.projects) do
      if projectID == prjt.ID then 
         -- print ("index= " .. i .. " / " .. prjt.ID .. " found ")
         deletingIndex = i
      end
   end
   -- delete converted index number
   for j = #t,1,-1 do
      if j == deletingIndex then
         -- print ("deleting index = " .. j)
         table.remove(t,j)
         globApp.projectsTblChanged = true
      end
   end
   gdsGui_saveLoad_saveProject ("savedProjectData.lua", globApp.projects, "globApp.projects")
end

function gdsGui_saveLoad_overwriteProjectData (id, dataLabel, newValue)

   for i, prjt in ipairs (globApp.projects) do
      if id == prjt.ID then 
         -- print ("before " .. prjt[dataLabel])
         prjt[dataLabel] = newValue

         -- print ("index= " .. i .. " / " .. prjt.ID .. " found /" .. prjt[dataLabel]) 

         gdsGui_saveLoad_sortProjectsTable()

         gdsGui_saveLoad_saveProject ("savedProjectData.lua", globApp.projects, "globApp.projects")

         globApp.projectsTblChanged = true

      end
   end

end

-- GDS Lua table serializer — original implementation by Gateway Dynamic Software, LLC
-- Converts a Lua table to valid Lua source that can be reloaded with love.filesystem.load().
-- Handles nested tables, cycles, all primitive types, and function references.
function table.show(tbl, varName, baseIndent)
    varName    = varName    or "__unnamed__"
    baseIndent = baseIndent or ""

    local function encodeValue(v)
        local vt = type(v)
        if vt == "number" then
            -- tostring() on these yields "inf"/"-inf"/"nan" — not valid Lua
            -- numeral literals, so load()ing them back would resolve as an
            -- undefined global (silently nil) instead of round-tripping.
            if v ~= v then
                return "(0/0)"
            elseif v == math.huge then
                return "math.huge"
            elseif v == -math.huge then
                return "-math.huge"
            end
            return tostring(v)
        elseif vt == "boolean" then
            return tostring(v)
        elseif vt == "function" then
            local di = debug.getinfo(v, "S")
            if di.what == "C" then
                return string.format("%q", tostring(v) .. ", C function")
            end
            return string.format("%q", tostring(v) ..
                ", defined in (" .. di.linedefined ..
                "-" .. di.lastlinedefined .. ")" .. di.source)
        else
            return string.format("%q", tostring(v))
        end
    end

    if type(tbl) ~= "table" then
        return varName .. " = " .. encodeValue(tbl)
    end

    local chunks   = {}
    local deferred = {}
    local visited  = {}

    local function walk(node, path, pad, labelExpr)
        table.insert(chunks, pad .. labelExpr)

        if type(node) ~= "table" then
            chunks[#chunks] = chunks[#chunks] .. " = " .. encodeValue(node) .. ";\n"
            return
        end

        if visited[node] then
            chunks[#chunks] = chunks[#chunks] ..
                " = {}; -- " .. visited[node] .. " (self reference)\n"
            table.insert(deferred, path .. " = " .. visited[node] .. ";\n")
            return
        end

        visited[node] = path

        if next(node) == nil then
            chunks[#chunks] = chunks[#chunks] .. " = {};\n"
        else
            chunks[#chunks] = chunks[#chunks] .. " = {\n"
            for k, v in pairs(node) do
                local ek    = encodeValue(k)
                local child = string.format("%s[%s]", path, ek)
                local lbl   = string.format("[%s]", ek)
                walk(v, child, pad .. "   ", lbl)
            end
            table.insert(chunks, pad .. "};\n")
        end
    end

    walk(tbl, varName, baseIndent, varName)
    for _, s in ipairs(deferred) do table.insert(chunks, s) end
    return table.concat(chunks)
end

-- Data-only counterpart to table.show, for content that didn't originate on
-- this device (an imported .aeroref aircraft, a demoAircraftExport.lua
-- dropped in from another machine). gdsGui_saveLoad_loadFileContents runs a
-- file as Lua (love.filesystem.load + pcall) -- fine for the app's own saves,
-- but an imported file is attacker-controlled, and running it as code would
-- hand whoever crafted it the same love.filesystem/os/io access the app has.
-- This instead hand-parses the exact literal grammar table.show emits
-- (nested { [key] = value; } tables of strings/numbers/booleans, plus the
-- math.huge/(0/0) special forms) character-by-character -- it never calls
-- load/loadstring/dofile, so the input can only ever become a plain table,
-- never a running statement. A caller supplying anything else (an appended
-- statement, a function call as a value, a cyclic self-reference's deferred
-- assignment, nesting beyond GDSGUI_SAVELOAD_MAX_LITERAL_DEPTH) gets a parse
-- error instead of a result.
local GDSGUI_SAVELOAD_MAX_LITERAL_DEPTH = 64

local function gdsGui_saveLoad_parseLiteral(src)
    local pos = 1
    local len = #src

    local function fail(msg)
        error(string.format("parse error at byte %d: %s", pos, msg), 0)
    end

    local function skipWs()
        while pos <= len do
            local c = src:sub(pos, pos)
            if c == " " or c == "\t" or c == "\r" or c == "\n" then
                pos = pos + 1
            elseif src:sub(pos, pos + 1) == "--" then
                local nl = src:find("\n", pos, true)
                pos = nl and (nl + 1) or (len + 1)
            else
                break
            end
        end
    end

    local function peek()
        return src:sub(pos, pos)
    end

    local function expect(ch)
        skipWs()
        if src:sub(pos, pos) ~= ch then
            fail("expected '" .. ch .. "' but found '" .. peek() .. "'")
        end
        pos = pos + 1
    end

    -- Keyword match on a word boundary, so e.g. "truex" isn't misread as
    -- "true" followed by garbage that then fails somewhere else confusingly.
    local function matchKeyword(word)
        skipWs()
        if src:sub(pos, pos + #word - 1) == word then
            local after = src:sub(pos + #word, pos + #word)
            if after == "" or not after:match("[%w_]") then
                pos = pos + #word
                return true
            end
        end
        return false
    end

    local function parseIdent()
        skipWs()
        local s, e = src:find("^[%a_][%w_]*", pos)
        if not s then fail("expected identifier") end
        pos = e + 1
    end

    local function parseStringLiteral()
        if peek() ~= '"' then fail("expected string literal") end
        pos = pos + 1
        local out = {}
        while true do
            if pos > len then fail("unterminated string literal") end
            local c = src:sub(pos, pos)
            if c == '"' then
                pos = pos + 1
                break
            elseif c == "\\" then
                pos = pos + 1
                local e = src:sub(pos, pos)
                if e == "n" then out[#out+1] = "\n"; pos = pos + 1
                elseif e == "t" then out[#out+1] = "\t"; pos = pos + 1
                elseif e == "r" then out[#out+1] = "\r"; pos = pos + 1
                elseif e == "a" then out[#out+1] = "\a"; pos = pos + 1
                elseif e == "b" then out[#out+1] = "\b"; pos = pos + 1
                elseif e == "f" then out[#out+1] = "\f"; pos = pos + 1
                elseif e == "v" then out[#out+1] = "\v"; pos = pos + 1
                elseif e == "\\" then out[#out+1] = "\\"; pos = pos + 1
                elseif e == '"' then out[#out+1] = '"'; pos = pos + 1
                elseif e == "'" then out[#out+1] = "'"; pos = pos + 1
                elseif e == "\n" then out[#out+1] = "\n"; pos = pos + 1
                elseif e:match("%d") then
                    local s2, e2 = src:find("^%d%d?%d?", pos)
                    local n = tonumber(src:sub(s2, e2))
                    if not n or n > 255 then fail("invalid decimal escape") end
                    out[#out+1] = string.char(n)
                    pos = e2 + 1
                else
                    fail("unsupported escape sequence '\\" .. e .. "'")
                end
            else
                out[#out+1] = c
                pos = pos + 1
            end
        end
        return table.concat(out)
    end

    local function parseNumber()
        skipWs()
        local s, e = src:find("^%-?%d+%.?%d*", pos)
        if not s then fail("expected number") end
        local numStr = src:sub(s, e)
        pos = e + 1
        local es, ee = src:find("^[eE][%+%-]?%d+", pos)
        if es then
            numStr = numStr .. src:sub(es, ee)
            pos = ee + 1
        end
        local n = tonumber(numStr)
        if not n then fail("invalid numeral '" .. numStr .. "'") end
        return n
    end

    local parseValue, parseTable

    parseTable = function(depth)
        if depth > GDSGUI_SAVELOAD_MAX_LITERAL_DEPTH then fail("table nesting too deep") end
        expect("{")
        local t = {}
        skipWs()
        if peek() == "}" then
            pos = pos + 1
            return t
        end
        while true do
            skipWs()
            if peek() == "}" then pos = pos + 1; break end
            expect("[")
            skipWs()
            local key
            if peek() == '"' then
                key = parseStringLiteral()
            else
                key = parseNumber()
            end
            expect("]")
            expect("=")
            t[key] = parseValue(depth + 1)
            skipWs()
            local c = peek()
            if c == ";" or c == "," then pos = pos + 1 end
            skipWs()
            if peek() == "}" then pos = pos + 1; break end
        end
        return t
    end

    parseValue = function(depth)
        skipWs()
        local c = peek()
        if c == "{" then
            return parseTable(depth)
        elseif c == '"' then
            return parseStringLiteral()
        elseif matchKeyword("true") then
            return true
        elseif matchKeyword("false") then
            return false
        elseif matchKeyword("math.huge") then
            return math.huge
        elseif matchKeyword("-math.huge") then
            return -math.huge
        elseif src:sub(pos, pos + 4) == "(0/0)" then
            pos = pos + 5
            return 0/0
        else
            return parseNumber()
        end
    end

    skipWs()
    parseIdent() -- the "varName" left of "=" -- discarded, caller doesn't need it
    expect("=")
    local value = parseValue(1)
    skipWs()
    if peek() == ";" then pos = pos + 1 end
    skipWs()
    if pos <= len then
        fail("unexpected trailing content after top-level value")
    end
    return value
end

-- Public entry point: never raises, always returns (ok, valueOrErrorMessage).
function gdsGui_saveLoad_parseDataLiteral(src)
    local ok, result = pcall(gdsGui_saveLoad_parseLiteral, src)
    if not ok then
        return false, result
    end
    return true, result
end

-- Reads and parses an untrusted data file (one written by table.show, but
-- not necessarily by THIS install -- an imported aircraft export) without
-- ever executing it. Caps the file size before doing any parse work, since
-- a hostile file doesn't need to be a valid export to make the parser (or
-- the write that landed it on disk) do a lot of work. Returns the parsed
-- table, or nil plus an error message.
local GDSGUI_SAVELOAD_UNTRUSTED_MAX_BYTES = 2 * 1024 * 1024

function gdsGui_saveLoad_loadUntrustedDataFile(strFileName, maxBytes)
    maxBytes = maxBytes or GDSGUI_SAVELOAD_UNTRUSTED_MAX_BYTES
    local info = love.filesystem.getInfo(strFileName)
    if not info then return nil, "file not found" end
    if info.size and info.size > maxBytes then
        return nil, "file too large (" .. tostring(info.size) .. " bytes)"
    end
    local contents, readErr = love.filesystem.read(strFileName)
    if not contents then
        return nil, "could not read file: " .. tostring(readErr)
    end
    if #contents > maxBytes then
        return nil, "file too large"
    end
    local ok, result = gdsGui_saveLoad_parseDataLiteral(contents)
    if not ok then
        return nil, result
    end
    return result
end

--loads all available project data from file system files see lib
 gdsGui_saveLoad_loadFileContents ("savedProjectData.lua") 