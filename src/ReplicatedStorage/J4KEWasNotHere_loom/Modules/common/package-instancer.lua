local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local PackagesTag = "package-directory/@jakeboygamer64"
local DevPackagesTag = "package-directory-dev/@jakeboygamer64"

local PackageNameFormat = "%s_%s@%d.%d.%d"
local SharedOrigin = ReplicatedStorage
local ServerOrigin = ServerScriptService

local toml_formatter = require(script.Parent:FindFirstAncestor("Modules").files[".toml-formatter"])

local PackageModule = {}
PackageModule.PackagesTag = PackagesTag
PackageModule.DevPackagesTag = DevPackagesTag

-- Utility

local function resolveRealm(realm)
	if typeof(realm) == "Instance" then
		return realm, "Packages", PackagesTag
	elseif realm == "server" or realm == true then
		return ServerOrigin, "Packages", PackagesTag
	elseif realm == "dev" then
		return SharedOrigin, "DevPackages", DevPackagesTag
	else
		return SharedOrigin, "Packages", PackagesTag
	end
end

local function getPackageBase(name)
	return name:match("^(.-)@") or name
end

local function getPackageIdentifier(name)
	local scopePackage = name:match("^(.-)@") or name
	local scope, package = scopePackage:match("^([^/]+)/([^/]+)$")
	if scope and package then
		return scope .. "/" .. package
	end
	return scopePackage
end

local function getPackageDisplayName(name)
	local packageName = tostring(name or "")
	return packageName:match("([^/]+)$") or packageName
end

local function getGenericArguments(genericParams)
	local parameters = genericParams:sub(2, -2)
	local arguments = {}
	local parameterStart = 1
	local nestedDepth = 0

	local function addArgument(parameter)
		local name, suffix = parameter:match("^%s*([%a_][%w_]*)(.*)$")
		assert(name, ("Invalid generic parameter: %s"):format(parameter))
		if suffix:match("^%s*%.%.%.") then
			name ..= "..."
		end
		table.insert(arguments, name)
	end

	for index = 1, #parameters do
		local character = parameters:sub(index, index)
		if character == "{" or character == "(" or character == "[" or character == "<" then
			nestedDepth += 1
		elseif character == "}" or character == ")" or character == "]" or character == ">" then
			nestedDepth -= 1
		elseif character == "," and nestedDepth == 0 then
			addArgument(parameters:sub(parameterStart, index - 1))
			parameterStart = index + 1
		end
	end

	addArgument(parameters:sub(parameterStart))
	return "<" .. table.concat(arguments, ", ") .. ">"
end

local function getFolderVersion(name)
	return (tostring(name or ""):match("@(.+)$")) or nil
end

local function serializeList(values)
	local normalized = {}
	for _, value in ipairs(values or {}) do
		if value and tostring(value) ~= "" then
			table.insert(normalized, tostring(value))
		end
	end
	table.sort(normalized)
	return table.concat(normalized, ",")
end

local function getDependencyKeys(wallyData)
	local keys = {}
	if type(wallyData) ~= "table" then
		return keys
	end

	for _, section in ipairs({ "dependencies", "dev-dependencies", "server-dependencies" }) do
		local deps = wallyData[section]
		if type(deps) == "table" then
			for alias in pairs(deps) do
				table.insert(keys, tostring(alias))
			end
		end
	end

	table.sort(keys)
	return keys
end

local function getDependencyMap(wallyData)
	local dependencies = {}
	if type(wallyData) ~= "table" then
		return dependencies
	end

	for _, section in ipairs({ "dependencies", "dev-dependencies", "server-dependencies" }) do
		local sectionDependencies = wallyData[section]
		if type(sectionDependencies) == "table" then
			for alias, specifier in pairs(sectionDependencies) do
				dependencies[tostring(alias)] = tostring(specifier)
			end
		end
	end

	return dependencies
end

local function toString(str)
	local a1 = (type(str) == "string") and str or nil
	return (a1 and #a1 > 0) and a1 or nil
end

local function new(className, properties)
	local ok, obj = pcall(Instance.new, className)
	if not ok then
		warn(`[instancer]: {obj}`)
		return nil
	end
	for property, value in pairs(properties) do
		local setOk, err = pcall(function()
			obj[property] = value
		end)
		if not setOk then
			warn(`[instancer]: {err}`)
		end
	end
	return obj
end

local function getPathTo(origin, object)
	if object == origin then
		return "./"
	end

	local originLineage = {}
	local current = origin
	while current do
		originLineage[current] = true
		current = current.Parent
	end

	local downSegments = {}
	local commonAncestor = nil
	current = object
	while current do
		if originLineage[current] then
			commonAncestor = current
			break
		end
		table.insert(downSegments, 1, current.Name)
		current = current.Parent
	end

	if not commonAncestor then
		warn(
			`[getPathTo]: no common ancestor between "{origin:GetFullName()}" and "{object:GetFullName()}"`
		)
		return object:GetFullName()
	end

	local upCount = 0
	current = origin
	while current and current ~= commonAncestor do
		upCount += 1
		current = current.Parent
	end

	local parts: { string } = {}

	if upCount == 0 or (upCount == 1 and #downSegments > 0) then
		table.insert(parts, ".")
	else
		for _ = 1, upCount do
			table.insert(parts, "..")
		end
	end

	for _, segment in ipairs(downSegments) do
		table.insert(parts, segment)
	end

	return table.concat(parts, "/")
end

local function toInstance(inst)
	return typeof(inst) == "Instance" and inst or nil
end

local function unpackTo(inst, parent)
	parent = toInstance(parent) or inst.Parent

	for _, child in inst:GetChildren() do
		child.Parent = parent
	end

	inst:Destroy()
end

local function getPackageEntryPoint(folder)
	folder = toInstance(folder)
	if not folder then
		return nil
	end

	local entryPointPath = folder:GetAttribute("loomEntryPointPath")
	if type(entryPointPath) == "string" then
		local current = folder
		for segment in entryPointPath:gmatch("[^/]+") do
			if segment ~= "." then
				current = current and current:FindFirstChild(segment)
			end
		end
		if current and current:IsA("ModuleScript") then
			return current
		end
	end

	local explicit = folder:FindFirstChild("init", true) or folder:FindFirstChild("init.lua", true)
	if explicit and explicit:IsA("ModuleScript") then
		return explicit
	end

	return nil
end

local function unpackModuleRoot(source, reference)
	source = toInstance(source)
	reference = toInstance(reference)
	if not source or not reference then
		return false
	end

	local moduleRoot = reference.Parent
	if not moduleRoot or moduleRoot == source then
		return false
	end

	if reference:IsDescendantOf(moduleRoot) then
		reference.Parent = source
	end

	unpackTo(moduleRoot, source)
	return true
end

-- Folder Helpers

local function create_folder(name, tag)
	local folder = new("Folder", { Name = name or "Packages" })
	folder:AddTag(tag or PackagesTag)
	local index = new("Folder", { Name = "_Index", Parent = folder })
	return folder, index
end

local function create_package_directory(creator, name, major, minor, patch)
	return new("Folder", {
		Name = PackageNameFormat:format(
			toString(creator) or "unknown",
			toString(name) or "untitled",
			tonumber(major) or 1,
			tonumber(minor) or 0,
			tonumber(patch) or 0
		),
	})
end

-- Smart Merge

local function merge_packages(folders, name, tag)
	local spillParent = (folders[1] and folders[1].Parent) or SharedOrigin
	local folder, index = create_folder(name or "Packages", tag)
	folder.Parent = spillParent

	for _, src in ipairs(folders) do
		for _, item in ipairs(src:GetChildren()) do
			if item.Name == "_Index" then
				for _, pkg in ipairs(item:GetChildren()) do
					if not index:FindFirstChild(pkg.Name) then
						pkg.Parent = index
					end
				end
			else
				item.Parent = folder
			end
		end
		src:Destroy()
	end

	return folder
end

-- Discovery

local function update_missing_files(packages)
	if not packages:FindFirstChild("_Index") then
		new("Folder", { Name = "_Index", Parent = packages })
	end
end

local function find_packages(realm)
	local origin, folderName, tag = resolveRealm(realm)
	local seen = {}
	local found = {}

	for _, folder in ipairs(CollectionService:GetTagged(tag)) do
		if folder:IsDescendantOf(origin) and not seen[folder] then
			seen[folder] = true
			update_missing_files(folder)
			table.insert(found, folder)
		end
	end

	local plain = origin:FindFirstChild(folderName)
	if plain and not seen[plain] then
		seen[plain] = true
		update_missing_files(plain)
		table.insert(found, plain :: Folder)
	end

	if #found == 0 then
		return nil
	elseif #found == 1 then
		return found[1]
	else
		return merge_packages(found, folderName, tag)
	end
end

local function create_packages(name, realm)
	local origin, defaultName, tag = resolveRealm(realm)
	name = name or defaultName

	local existing = find_packages(realm)
	if existing then
		if existing.Name ~= name then
			existing.Name = name
		end
		return existing
	end

	local folder, index = create_folder(name, tag)
	folder.Parent = origin
	return folder, index
end

local function findDirector(packages, alias, specifier)
	local director = packages:FindFirstChild(alias)
	if director and director:IsA("ModuleScript") then
		return director
	end
	if type(specifier) ~= "string" then
		return nil
	end
	local packageIdentifier = getPackageIdentifier(specifier:match("^([^@]+)") or "")
	for _, child in ipairs(packages:GetChildren()) do
		if
			child:IsA("ModuleScript")
			and child:GetAttribute("loomPackageIdentifier") == packageIdentifier
		then
			return child
		end
	end
	return nil
end

-- A package's dependencies can live in another realm (a shared package with a
-- server-only dependency, for example), so search its own realm first.
local function getSearchRealms(realm)
	if typeof(realm) == "Instance" then
		return { realm } -- custom install targets stay self-contained
	elseif realm == "server" or realm == true then
		return { "server", "shared" }
	elseif realm == "dev" then
		return { "dev", "shared", "server" }
	end
	return { "shared", "server" }
end

-- Relative paths are only used inside one service. Across services (e.g.
-- ReplicatedStorage -> ServerScriptService) require the instance directly.
local function getRequireCode(source, target)
	for _, service in ipairs({ ReplicatedStorage, ServerScriptService }) do
		if target:IsDescendantOf(service) and not source:IsDescendantOf(service) then
			local expression = `game:GetService("{service.ClassName}")`
			local names = {}
			local current = target
			while current ~= service do
				table.insert(names, 1, current.Name)
				current = current.Parent
			end
			for _, name in ipairs(names) do
				expression ..= (":WaitForChild(%q)"):format(name)
			end
			return `return require({expression})`
		end
	end
	return `return require("{getPathTo(source, target)}")`
end

local function createLocalDependencyDirectors(source, dependencies, realm)
	for _, alias in ipairs(getDependencyKeys({ dependencies = dependencies })) do
		local targetDirector = nil
		local specifier = dependencies[alias]
		for _, searchRealm in ipairs(getSearchRealms(realm)) do
			local packages = find_packages(searchRealm)
			targetDirector = packages and findDirector(packages, alias, specifier)
			if targetDirector then
				break
			end
		end

		if targetDirector and targetDirector:IsA("ModuleScript") then
			local existing = source:FindFirstChild(alias)
			if existing then
				existing:Destroy()
			end

			local moduleRef = new("ModuleScript", {
				Name = alias,
				Parent = source,
				Source = getRequireCode(source, targetDirector),
			})
			if moduleRef then
				moduleRef:SetAttribute("loomManaged", true)
				moduleRef:SetAttribute("loomManagedTag", PackagesTag)
				moduleRef:SetAttribute("loomDependencyAlias", alias)
				moduleRef:SetAttribute("loomPackageRealm", tostring(realm))
			end

			local robloxPackages = source:FindFirstChild("roblox_packages")
			local packageShim = robloxPackages and robloxPackages:FindFirstChild(alias)
			if packageShim and packageShim:IsA("ModuleScript") then
				local escapedAlias = alias:gsub("([^%w])", "%%%1")
				local requirePattern = "script%.Parent%.Parent%.Parent(%[%s*['\"]"
					.. escapedAlias
					.. "['\"]%s*%])"
				local rewrittenSource, replacements =
					packageShim.Source:gsub(requirePattern, "script.Parent.Parent%1")
				if replacements > 0 then
					packageShim.Source = rewrittenSource
				end
			end
		end
	end
end

local function syncWallyModule(source, wallyData, includeWallyToml)
	local existing = source:FindFirstChild("wally.toml")
	if includeWallyToml ~= false and wallyData then
		toml_formatter.create(wallyData, source)
	elseif existing then
		existing:Destroy()
	end
end

local function setPackageMetadata(source, realm, wallyData, packageIdentifier, version)
	if not source or not source:IsA("Folder") then
		return
	end

	local sourceTag = (realm == "dev") and DevPackagesTag or PackagesTag
	local deps = getDependencyKeys(wallyData)
	local packageId =
		tostring(packageIdentifier or getPackageIdentifier(source.Name) or source.Name)
	local installedVersion = tostring(version or getFolderVersion(source.Name) or "")

	source:SetAttribute("loomManaged", true)
	source:SetAttribute("loomManagedTag", sourceTag)
	source:SetAttribute("loomPackageIdentifier", packageId)
	source:SetAttribute("loomPackageVersion", installedVersion)
	source:SetAttribute("loomPackageRealm", tostring(realm or "shared"))
	source:SetAttribute(
		"loomInstallationSource",
		(realm == "server") and "server" or (realm == "dev") and "dev" or "shared"
	)
	source:SetAttribute("loomDependencyList", serializeList(deps))
	source:SetAttribute("loomDependencyMap", HttpService:JSONEncode(getDependencyMap(wallyData)))
	source:SetAttribute("loomReferenceCount", 0)
	source:SetAttribute("loomRootPackage", true)
end

local function getPackageRecord(folder, realm)
	if not folder or not folder:IsA("Folder") then
		return nil
	end

	local packageId = tostring(
		folder:GetAttribute("loomPackageIdentifier")
			or getPackageIdentifier(folder.Name)
			or folder.Name
	)
	local version =
		tostring(folder:GetAttribute("loomPackageVersion") or getFolderVersion(folder.Name) or "")
	local dependencies = {}
	local wallyToml = folder:FindFirstChild("wally.toml")
		or folder:FindFirstChild(".wally")
		or folder:FindFirstChild("wally")
	if wallyToml and wallyToml:IsA("ModuleScript") then
		local ok, wallyData = pcall(require, wallyToml)
		if ok and typeof(wallyData) == "table" then
			for _, alias in ipairs(getDependencyKeys(wallyData)) do
				table.insert(dependencies, alias)
			end
		end
	end

	local rootModule = nil
	local rootPackages = find_packages(realm)
	if rootPackages then
		for _, child in ipairs(rootPackages:GetChildren()) do
			if
				child:IsA("ModuleScript")
				and (
					child:GetAttribute("loomPackageIdentifier") == packageId
					or child.Name == packageId
				)
			then
				rootModule = child
				break
			end
		end
	end

	return {
		id = packageId,
		name = packageId,
		version = version,
		realm = tostring(realm or "shared"),
		folder = folder,
		dependencies = dependencies,
		rootModule = rootModule,
		isRoot = rootModule ~= nil,
		managedTag = tostring(folder:GetAttribute("loomManagedTag") or ""),
		installedSource = tostring(
			folder:GetAttribute("loomInstallationSource") or realm or "shared"
		),
		referenceCount = tonumber(folder:GetAttribute("loomReferenceCount")) or 0,
	}
end

local function scanManagedPackages(realm)
	local results = {}
	local packages = find_packages(realm)
	if not packages then
		return results
	end

	local index = packages:FindFirstChild("_Index")
	if not index then
		return results
	end

	for _, child in ipairs(index:GetChildren()) do
		if child:IsA("Folder") then
			local record = getPackageRecord(child, realm)
			if record then
				table.insert(results, record)
			end
		end
	end

	return results
end

-- Checks all three realms' `_Index` folders for a package matching
-- scope/packageName (optionally pinned to a specific version). Returns
-- realm, sourceFolder, reference if found, or nil.
local function find_installed(scope, packageName, version)
	local base = ("%s_%s"):format(scope, packageName)
	local key = version and ("%s@%s"):format(base, version) or nil

	for _, realm in ipairs({ "shared", "server", "dev" }) do
		local p = find_packages(realm)
		if p then
			local index = p:FindFirstChild("_Index")
			if index then
				for _, child in ipairs(index:GetChildren()) do
					local matches = (key and child.Name == key)
						or (not key and getPackageBase(child.Name) == base)

					if matches then
						local reference = getPackageEntryPoint(child)
						return reference, child
					end
				end
			end
		end
	end

	return nil
end

PackageModule.inst = new
PackageModule.createPackages = create_packages
PackageModule.findInstalled = find_installed
PackageModule.scanManagedPackages = scanManagedPackages

PackageModule.getManagedPackageSummary = function()
	local entries = {}
	for _, realm in ipairs({ "shared", "server", "dev" }) do
		for _, entry in ipairs(scanManagedPackages(realm)) do
			table.insert(entries, entry)
		end
	end
	return entries
end

PackageModule.removePackage = function(realm, packageId, version)
	local packages = find_packages(realm)
	if not packages then
		return false
	end

	local index = packages:FindFirstChild("_Index")
	if not index then
		return false
	end

	local targetId = tostring(packageId or "")
	local targetVersion = tostring(version or "")
	local removed = false

	for _, child in ipairs(index:GetChildren()) do
		if child:IsA("Folder") then
			local childId = tostring(child:GetAttribute("loomPackageIdentifier") or "")
			local childVersion = tostring(
				child:GetAttribute("loomPackageVersion") or getFolderVersion(child.Name) or ""
			)
			local nameMatches = childId == targetId or getPackageBase(child.Name) == targetId
			local versionMatches = targetVersion == "" or childVersion == targetVersion
			if nameMatches and versionMatches then
				child:Destroy()
				removed = true
			end
		end
	end

	for _, child in ipairs(packages:GetChildren()) do
		if child:IsA("ModuleScript") then
			local childId = tostring(child:GetAttribute("loomPackageIdentifier") or "")
			if childId == targetId or child.Name == targetId then
				child:Destroy()
				removed = true
			end
		end
	end

	return removed
end

PackageModule.linkAllLocalDependencies = function(realm)
	local p = find_packages(realm)
	if not p then
		return
	end
	local index = p:FindFirstChild("_Index")
	if not index then
		return
	end

	for _, sourceFolder in ipairs(index:GetChildren()) do
		if sourceFolder:IsA("Folder") then
			local wallyTomlModule = sourceFolder:FindFirstChild("wally.toml")
				or sourceFolder:FindFirstChild(".wally")
				or sourceFolder:FindFirstChild("wally")
			local dependencies = nil

			if wallyTomlModule and wallyTomlModule:IsA("ModuleScript") then
				local success, wallyData = pcall(require, wallyTomlModule)
				if success and typeof(wallyData) == "table" then
					dependencies = getDependencyMap(wallyData)
				end
			end

			if not dependencies then
				local encodedMap = sourceFolder:GetAttribute("loomDependencyMap")
				if type(encodedMap) == "string" then
					local ok, decoded = pcall(function()
						return HttpService:JSONDecode(encodedMap)
					end)
					if ok and type(decoded) == "table" then
						dependencies = decoded
					end
				end
			end

			if not dependencies then
				dependencies = {}
				for alias in
					tostring(sourceFolder:GetAttribute("loomDependencyList") or ""):gmatch("[^,]+")
				do
					dependencies[alias] = ""
				end
			end

			createLocalDependencyDirectors(sourceFolder, dependencies, realm)
		end
	end
end

PackageModule.createPackageDirectory = function(realm, creator, name, major, minor, patch)
	local p = find_packages(realm)
	local f = create_package_directory(creator, name, major, minor, patch)
	if p then
		local index = p:FindFirstChild("_Index")
		if not index then
			index = new("Folder", { Name = "_Index", Parent = p })
		end

		f.Parent = index
	end
	return f
end

PackageModule.addPackage = function(
	realm,
	data: {
		creator: string,
		wally: { [string]: any },
		name: string,
		major: number,
		minor: number,
		patch: number,
		source: Folder,
		display: string?,
		reference: ModuleScript?,
		includeDirectors: boolean?,
		includeWallyToml: boolean?,
	}
)
	local p, index = find_packages(realm)
	local reference = data.reference or getPackageEntryPoint(data.source)

	data.source.Parent = index
	data.source:SetAttribute(
		"loomEntryPointPath",
		reference and getPathTo(data.source, reference) or nil
	)
	local packageIdentifier = (data.wally and data.wally.package and data.wally.package.name)
		or ((data.creator and data.name) and (tostring(data.creator) .. "/" .. tostring(data.name)))
		or (data.name or data.source.Name)
	setPackageMetadata(
		data.source,
		realm,
		data.wally,
		packageIdentifier,
		(
			data.source.Name:match("@(.+)$")
			or tostring(data.major)
				.. "."
				.. tostring(data.minor)
				.. "."
				.. tostring(data.patch)
		)
	)

	if not p then
		warn(`[PackageModule]: no package folder found for realm "{tostring(realm)}", creating..`)
		p, index = create_packages(nil, realm)
	end

	syncWallyModule(data.source, data.wally, data.includeWallyToml)
	if data.wally then
		if data.includeDirectors ~= false then
			createLocalDependencyDirectors(data.source, getDependencyMap(data.wally), realm)
		end
	end

	if not reference then
		-- No init/entry point was found (via zip decompression or folder
		-- search). Rather than aborting the import, leave the package
		-- as-is under _Index and skip creating a director (proxy
		-- require) ModuleScript for it, since there's nothing to point to.
		return nil, nil, true
	end

	local f = create_package_directory(data.creator, data.name, data.major, data.minor, data.patch)

	local code = getPathTo(f, reference)
	local name = getPackageDisplayName(toString(data.display) or packageIdentifier)

	local m = nil
	if p:FindFirstChild(name) then
		for _, v in ipairs(p:GetChildren()) do
			if v.Name == name and v:IsA("ModuleScript") then
				warn(`[PackageModule]: duplicate package "{name}"`)
				m = v
				break
			end
		end
	else
		m = new("ModuleScript", { Name = name, Source = code, Parent = p })
	end

	return m, reference, true
end

PackageModule.syncPackage = function(
	realm,
	data: {
		source: Folder,
		wally: { [string]: any },
		name: string?,
		displayName: string?,
		reference: ModuleScript?,
		unpackSrc: boolean?,
		includeDirectors: boolean?,
		includeWallyToml: boolean?,
	}
)
	local p = find_packages(realm)

	if not p then
		p = create_packages(nil, realm)
	end

	local index = p:FindFirstChild("_Index")
	if not index then
		index = new("Folder", { Name = "_Index", Parent = p })
	end

	local reference = data.reference or getPackageEntryPoint(data.source)

	local packageIdentifier = (data.wally and data.wally.package and data.wally.package.name)
		or (data.name or data.source.Name)
	local displayName = (data.displayName and data.displayName ~= "")
			and getPackageDisplayName(data.displayName)
		or getPackageDisplayName(packageIdentifier)

	for _, child in ipairs(index:GetChildren()) do
		if child.Name == displayName then
			child:Destroy()
		else
			local base = child.Name:gsub("@.+$", ""):gsub("%-%d+%.%d+%.%d+$", "")
			if base == displayName then
				child:Destroy()
			end
		end
	end

	local newBase = getPackageBase(data.source.Name)

	for _, child in ipairs(index:GetChildren()) do
		if child ~= data.source and getPackageBase(child.Name) == newBase then
			child:Destroy()
		end
	end

	data.source.Parent = index
	if data.unpackSrc == true and reference then
		unpackModuleRoot(data.source, reference)
	end
	data.source:SetAttribute(
		"loomEntryPointPath",
		reference and getPathTo(data.source, reference) or nil
	)
	setPackageMetadata(
		data.source,
		realm,
		data.wally,
		packageIdentifier,
		(data.source.Name:match("@(.+)$") or "")
	)

	syncWallyModule(data.source, data.wally, data.includeWallyToml)
	if data.wally then
		if data.includeDirectors ~= false then
			createLocalDependencyDirectors(data.source, getDependencyMap(data.wally), realm)
		end
	end

	if not reference then
		-- No init/entry point was found (via zip decompression or folder
		-- search). Rather than aborting the import, leave the package
		-- as-is under _Index and skip creating a director (proxy
		-- require) ModuleScript for it, since there's nothing to point to.
		return nil, nil, true
	end

	local m

	for _, child in ipairs(p:GetChildren()) do
		if
			child:IsA("ModuleScript")
			and (
				child:GetAttribute("loomPackageIdentifier") == packageIdentifier
				or child.Name == packageIdentifier
			)
		then
			m = child
			break
		end
	end

	if not m then
		for _, child in ipairs(p:GetChildren()) do
			if child:IsA("ModuleScript") and child.Name == displayName then
				m = child
				break
			end
		end
	end

	for _, child in ipairs(p:GetChildren()) do
		if child.Name == displayName and not child:IsA("ModuleScript") then
			child:Destroy()
		end
	end

	if not m then
		m = new("ModuleScript", {
			Name = displayName,
			Parent = p,
		})
	end
	m.Name = displayName
	m:SetAttribute("loomPackageIdentifier", packageIdentifier)

	local attributes = data.source:GetAttributes()
	local desc, license = nil, nil

	for name, value in attributes do
		if name == "description" then
			desc = value
		elseif name == "license" then
			license = value
		end
	end

	local sourceLines = {}
	if type(desc) == "string" and desc ~= "" then
		table.insert(sourceLines, "--> " .. desc)
	end
	if type(license) == "string" and license ~= "" then
		table.insert(sourceLines, "-- License: " .. license)
	end

	local referencePath = getPathTo(m, reference)
	table.insert(sourceLines, ([[local main = require(%q)]]):format(referencePath))
	for line in reference.Source:gmatch("[^\r\n]+") do
		local typeName, genericParams =
			line:match("^%s*export%s+type%s+([%a_][%w_]*)(%s*<[^>]+>)%s*=")
		if not typeName then
			typeName = line:match("^%s*export%s+type%s+([%a_][%w_]*)%s*=")
			genericParams = ""
		end
		if typeName then
			local genericArguments = ""
			if genericParams ~= "" then
				genericArguments = getGenericArguments(genericParams)
			end
			table.insert(
				sourceLines,
				("export type %s%s = main.%s%s"):format(
					typeName,
					genericParams,
					typeName,
					genericArguments
				)
			)
		end
	end

	table.insert(sourceLines, "return main")
	m.Source = table.concat(sourceLines, "\n")

	return m, reference, true
end

return PackageModule
