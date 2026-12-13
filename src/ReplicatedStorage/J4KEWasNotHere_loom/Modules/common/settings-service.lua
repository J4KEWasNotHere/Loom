local PluginSettingsService = {}
PluginSettingsService.__index = PluginSettingsService

local DEFAULT_SETTINGS = {
	unpackSrc = true,
	devMode = false,
	experimentalMode = false,
	includeDev = false,
	includeDirectors = true,
	includeWallyToml = true,
}

local instance = nil

local STORE_NAME = "__loom_settings"

local function getPlaceStore(create)
	local testService = game:GetService("TestService")
	local store = testService:FindFirstChild(STORE_NAME)
	if not store and create then
		store = Instance.new("Configuration")
		store.Name = STORE_NAME
		store.Parent = testService
	end
	return store
end

function PluginSettingsService.new(pluginInstance)
	local self = setmetatable({
		_store = {},
		_prefix = "J4KEWasNotHere_loom",
		_plugin = pluginInstance,
	}, PluginSettingsService)

	if not pluginInstance then
		warn(
			"[Loom-Settings]: No plugin instance provided — settings will NOT persist across sessions."
		)
		return self
	end

	for key in pairs(DEFAULT_SETTINGS) do
		local full = ("%s.%s"):format(self._prefix, key)
		local ok, v = pcall(function()
			return pluginInstance:GetSetting(full)
		end)

		if not ok then
			warn(`[Loom-Settings]: GetSetting failed for "{key}": {v}`)
		elseif v ~= nil then
			self._store[key] = v
		end
	end

	return self
end

function PluginSettingsService.init(pluginInstance)
	if instance then
		warn("[Loom-Settings]: init called more than once — returning existing instance.")
		return instance
	end
	instance = PluginSettingsService.new(pluginInstance)
	return instance
end

-- Called from every other module
function PluginSettingsService.getInstance()
	assert(
		instance,
		"[Loom-Settings]: Not initialized. Call PluginSettingsService.init(plugin) from the main script first."
	)
	return instance
end

function PluginSettingsService:set(key, value)
	if self:get(key) == value then
		return
	end
	self._store[key] = value

	local ok, err = pcall(function()
		getPlaceStore(true):SetAttribute(key, value)
	end)
	if not ok then
		warn(`[Loom-Settings]: Saving "{key}" to TestService failed: {err}`)
	end

	if self._plugin then
		local full = ("%s.%s"):format(self._prefix, key)
		local ok, err = pcall(function()
			self._plugin:SetSetting(full, value)
		end)
		if not ok then
			warn(`[Loom-Settings]: SetSetting failed for "{key}": {err}`)
		end
	end
end

function PluginSettingsService:get(key, fallback)
	local found = nil
	if self._plugin then
		local ok, stored = pcall(function()
			return self._plugin:GetSetting(("%s.%s"):format(self._prefix, key))
		end)
		if ok then
			found = stored
		end
	end

	if found == nil then
		local store = getPlaceStore(false)
		if store then
			found = store:GetAttribute(key)
		end
	end
	if found ~= nil then
		self._store[key] = found
	end

	local value = self._store[key]
	if value == nil then
		if fallback ~= nil then
			return fallback
		end
		return DEFAULT_SETTINGS[key]
	end
	return value
end

function PluginSettingsService:read()
	local settings = {}
	for key, defaultValue in pairs(DEFAULT_SETTINGS) do
		settings[key] = self:get(key, defaultValue)
	end
	return settings
end

function PluginSettingsService:write(settings)
	for key, value in pairs(settings) do
		self:set(key, value)
	end
end

function PluginSettingsService:reset()
	for key, value in pairs(DEFAULT_SETTINGS) do
		self:set(key, value)
	end
end

function PluginSettingsService:getDefaultSettings()
	return table.clone(DEFAULT_SETTINGS)
end

return PluginSettingsService
