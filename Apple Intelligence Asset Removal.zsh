#!/bin/zsh --no-rcs

####################################################################################################
#
# Apple Intelligence Asset Removal
#
####################################################################################################
#
# Description
#
#   Removes downloaded Apple Intelligence model sets through Apple's asset service (using an
#   embedded helper), blocks them from downloading again, restarts the asset daemons, and reports
#   the size before and after.
#
####################################################################################################
#
# HISTORY
#
#   Version 1.0.0, 12.17.2026, Mike Fredette (@beatlemike)
#
####################################################################################################

####################################################################################################
#
# Global Variables
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Jamf Parameters
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

report_only="${4:-"false"}"          # Jamf Parameter 4: set to "true" to only report model size

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Variable Types
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

asset_dir="/System/Library/AssetsV2"
asset_prefs="/Library/Preferences/com.apple.MobileAsset"
blocked_url="https://127.0.0.1:9/blocked/"
helper_path="/private/tmp/UAFReset_$$"    # Temporary home for the embedded helper

# Model set name to be reset and the asset folder we measure
typeset -A model_sets
model_sets=(
	"com.apple.modelcatalog"                               "com_apple_MobileAsset_UAF_FM_GenerativeModels"
	"com.apple.MobileAsset.UAF.FM.Visual"                  "com_apple_MobileAsset_UAF_FM_Visual"
	"com.apple.MobileAsset.UAF.FM.CodeLM"                  "com_apple_MobileAsset_UAF_FM_CodeLM"
	"com.apple.MobileAsset.UAF.Photos.MagicCleanup"        "com_apple_MobileAsset_UAF_Photos_MagicCleanup"
	"com.apple.MobileAsset.UAF.Photos.SpatialPhotosRelive" "com_apple_MobileAsset_UAF_Photos_SpatialPhotosRelive"
)

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# User
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Get the logged in user and their home folder
logged_in_user=$(/usr/bin/stat -f %Su /dev/console)
user_home=$(/usr/bin/dscl . -read "/Users/$logged_in_user" NFSHomeDirectory | /usr/bin/awk '{print $2}')

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Use the user's Logs folder if someone's logged in, otherwise the system Logs folder
if [[ -z "$logged_in_user" || "$logged_in_user" == "root" || "$logged_in_user" == "loginwindow" ]]; then
	log_dir="/Library/Logs/ORG"
else
	log_dir="$user_home/Library/Logs/ORG"
fi
log_name="Apple Intelligence Asset Removal $(/bin/date "+%Y-%m-%d %H.%M.%S").log"
logfile="$log_dir/$log_name"

####################################################################################################
#
# Functions
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Logs a timestamped message to terminal
logMe() {
	local msg="$1"
	local notimestamp="$2"

	if [[ -z "$msg" || -n "$notimestamp" ]]; then
		echo "$msg"
		[[ -n "$logfile" ]] && echo "$msg" >> "$logfile"
		return
	fi

	local ts
	ts=$(date "+%b %e %T")

	echo "$ts $msg"
	[[ -n "$logfile" ]] && echo "$ts $msg" >> "$logfile"
}

# Logs a success message
logSuccess() {
	logMe "✅ $1"
}

# Logs a warning message
logWarn() {
	logMe "⚠️ $1"
}

# Logs an error message
logError() {
	logMe "❌ $1"
}

# Logs the closing banner and exits with the given code
exitScript() {
	logMe ""
	logMe "================================================================" "banner"
	if [[ "$1" -eq 0 ]]; then
		logMe " ✅ Apple Intelligence Asset Removal Complete" "banner"
	else
		logMe " ❌ Apple Intelligence Asset Removal Failed ($1)" "banner"
	fi
	logMe "================================================================" "banner"

	exit "$1"
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Size Checks
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Ask asset service for size of models on disk in KB
getModelSizeKB() {
	local folder
	local asset_types=()

	# Folder names with dots instead of underscores are the asset types
	for folder in ${(v)model_sets}; do
		asset_types+=( "${folder//_/.}" )
	done

	/usr/bin/osascript -l JavaScript - "${asset_types[@]}" 2>&1 << 'JXA'
function run(argv) {
	ObjC.import('Foundation')

	// Load Apple's asset framework
	var loaded = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/UnifiedAssetFramework.framework').load
	if (!loaded) { return 'could not load UnifiedAssetFramework' }
	var manager = $.NSClassFromString('UAFAssetSetManager')
	if (!manager || manager.isNil()) { return 'UAFAssetSetManager not found' }

	// Get the inventory
	var info = manager.generateInformationWithError(null)
	if (!info || info.isNil()) { return 'asset inventory unavailable' }
	var data = info.isKindOfClass($.NSString) ? JSON.parse(ObjC.unwrap(info)) : ObjC.deepUnwrap(info)

	// Calculate the size of every model asset that's on the device
	var total = 0
	var assets = data.SystemAssets || []
	for (var i = 0; i < assets.length; i++) {
		var meta = assets[i].metadata || {}
		if (assets[i].isPresentOnDevice === true && argv.indexOf(meta.AssetType) >= 0) {
			total += Number(meta['com.apple.UnifiedAssetFramework.UnarchivedSize'] || meta['_UnarchivedSize'] || 0)
		}
	}
	return String(Math.round(total / 1024))
}
JXA
}

# Convert KB into GB string
formatSize() {
	/usr/bin/awk -v kb="${1}" 'BEGIN { printf "%.2f GB", kb / 1048576 }'
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Asset Removal
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Point each model's download at a closed local port so macOS can't pull it again
blockDownloads() {
	local set_name asset_type
	for set_name in ${(k)model_sets}; do
		asset_type="${model_sets[$set_name]//_/.}"
		/usr/bin/defaults write "${asset_prefs}" "DownloadServerBaseURLOverride-${asset_type}" -string "${blocked_url}"
	done
}

# Run mobileassetd's purge and cache clear
purgeCache() {
	/usr/libexec/mobileassetd purgeall >/dev/null 2>&1 || logWarn "purgeall failed."
	/usr/libexec/mobileassetd cache-clear >/dev/null 2>&1 || logWarn "cache-clear failed."
}

# Ask asset service to reset model set and run the helper as the logged-in user ($1 = set, $2 = user, $3 = uid)
resetModelSet() {
	/bin/launchctl asuser "${3}" /usr/bin/sudo -u "${2}" "${helper_path}" "${1}"
}

# Remove each model set that has a folder on disk
removeAssets() {
	local set_name result logged_in_uid

	# The asset service runs in the user's session, so we need someone logged in
	if [[ -z "$logged_in_user" || "$logged_in_user" == "root" || "$logged_in_user" == "loginwindow" ]]; then
		logWarn "No user logged in, skipping removal."
		return
	fi
	logged_in_uid=$(/usr/bin/id -u "${logged_in_user}")

	# Put the helper on disk
	if ! extractHelper; then
		logWarn "Could not extract UAFReset helper, skipping removal."
		return
	fi

	for set_name in ${(k)model_sets}; do
		if [[ -d "${asset_dir}/${model_sets[$set_name]}" ]]; then
			logMe "Removing ${set_name}..."
			result=$(resetModelSet "${set_name}" "${logged_in_user}" "${logged_in_uid}" 2>&1)
			if [[ "${result}" != "${set_name}: ok" ]]; then
				logWarn "${set_name}: ${result#${set_name}: }"
			fi
		fi
	done

	# Clean up the helper
	/bin/rm -f "${helper_path}"
}

# Restart the asset daemons so they reload their settings
restartDaemons() {
	/usr/bin/killall mobileassetd 2>/dev/null
	/usr/bin/killall triald 2>/dev/null
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Embedded Helper
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Write the embedded UAFReset helper to disk and make it runnable
extractHelper() {
	/usr/bin/base64 -D -o "${helper_path}" << 'B64' || return 1
PASTE_UAFReset.b64_CONTENTS_HERE
B64
	/bin/chmod 755 "${helper_path}"
}

####################################################################################################
#
# Do The Thing
#
####################################################################################################

/bin/mkdir -p "$log_dir"
[[ "$log_dir" == "$user_home"* ]] && /usr/sbin/chown -R "$logged_in_user" "$log_dir"
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Begin Log
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "================================================================" "banner"
logMe " Apple Intelligence Asset Removal" "banner"
logMe "================================================================" "banner"
logMe ""

# Make sure we're running as root
if [[ "${EUID}" -ne 0 ]]; then
	logError "Script must run as root."
	exitScript 1
fi

# Make sure someone is actually logged in (uncomment if the script requires a logged in user)
# if [[ -z "$logged_in_user" || "$logged_in_user" == "root" || "$logged_in_user" == "loginwindow" ]]; then
# 	logError "No user logged in"
# 	exitScript 1
# fi

logSuccess "Logged in user: $logged_in_user"
logSuccess "User home: $user_home"
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Model Size
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "----------------------------------------------------------------" "banner"
logMe " Model Size" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""

# Measure size before removal
before_kb=$(getModelSizeKB)

# Make sure the asset service gave us a number
if [[ ! "${before_kb}" =~ ^[0-9]+$ ]]; then
	logError "Could not read model size: ${before_kb}"
	exitScript 1
fi

logMe "Current model size: $(formatSize "${before_kb}")"

# Stop here if we're only reporting the size
if [[ "${report_only}" == "true" ]]; then
	exit 0
fi

logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Removal
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "----------------------------------------------------------------" "banner"
logMe " Removal" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""

logMe "Blocking model downloads..."
blockDownloads

# Only clear the cache and remove assets if there were assets to begin with
if (( before_kb > 0 )); then
	logMe "Triggering cache clearance..."
	purgeCache
	removeAssets
fi

logMe "Restarting asset daemons..."

restartDaemons
/bin/sleep 2

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Verification
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Measure size after removal
after_kb=$(getModelSizeKB)

# Make sure the asset service gave us a number
if [[ ! "${after_kb}" =~ ^[0-9]+$ ]]; then
	logError "Could not read model size: ${after_kb}"
	exitScript 1
fi

# Only report the new size if there were assets to begin with
if (( before_kb > 0 )); then
	logMe ""
	logMe "----------------------------------------------------------------" "banner"
	logMe " Verification" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""
	logMe "New model size: $(formatSize "${after_kb}")"
fi

####################################################################################################
#
# Exit
#
####################################################################################################

if (( before_kb == 0 && after_kb == 0 )); then
	logMe "Apple Intelligence assets not found."
	exitScript 0
elif (( after_kb == 0 )); then
	logSuccess "Apple Intelligence assets removed."
	exitScript 0
else
	logWarn "$(formatSize "${after_kb}") of assets still present."
	exitScript 1
fi
