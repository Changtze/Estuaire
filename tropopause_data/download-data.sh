#!/usr/bin/env bash
# Download public SLCS data with GNU Wget.

usage() {
	cat <<HELP
Usage: ${0##*/} URL [-p PATTERN] [-o DIR] [-y YEAR|START-END] [-l]

  URL                    HTTPS DataPub URL under /slcs/; end directories with /
  -p, --pattern PATTERN  Wget filename filter for directories, e.g. '*.nc'
  -o, --output DIR       local output directory (default: current directory)
  -y, --years RANGE     one year or an inclusive range, e.g. 2020-2023;
                         URL must be the parent of the year directories
  -l, --list            list files in each directory without downloading
  -h, --help            show this help

Options may appear before or after URL. Normal downloads resume incomplete
files, but matching sizes do not prove integrity. Listing requires a directory
URL and shows direct files only, without descending into subdirectories.
HELP
}

error() {
	printf 'Error: %s\n' "$1" >&2
	exit 2
}

url=
pattern=
outdir=.
years=
pattern_set=0
output_set=0
years_set=0
list_mode=0

while [[ $# -gt 0 ]]; do
	case $1 in
		-h|--help) usage; exit 0 ;;
		-l|--list)
			[[ $list_mode == 0 ]] || error '--list was specified more than once.'
			list_mode=1; shift ;;
		-p|--pattern)
			[[ $pattern_set == 0 ]] || error 'PATTERN was specified more than once.'
			[[ $# -ge 2 && -n $2 && $2 != -* && $2 != *://* ]] || error "$1 requires a nonempty filename pattern."
			pattern=$2; pattern_set=1; shift 2 ;;
		-o|--output)
			[[ $output_set == 0 ]] || error 'OUTPUT was specified more than once.'
			[[ $# -ge 2 && -n $2 && $2 != -* && $2 != *://* ]] || error "$1 requires a nonempty directory."
			outdir=$2; output_set=1; shift 2 ;;
		-y|--years)
			[[ $years_set == 0 ]] || error 'YEARS was specified more than once.'
			[[ $# -ge 2 && -n $2 && $2 != -* && $2 != *://* ]] || error "$1 requires a year or year range."
			years=$2; years_set=1; shift 2 ;;
		-*) error "Unknown option: $1" ;;
		*) [[ -z $url ]] || error 'Exactly one URL is required.'
		   url=$1; shift ;;
	esac
done

[[ -n $url ]] || { usage >&2; exit 2; }
root=https://datapub.fz-juelich.de/
[[ $url == "${root}slcs/"* ]] || error 'URL must be an HTTPS URL under https://datapub.fz-juelich.de/slcs/.'
path=${url#"$root"}
[[ $path == slcs/?* ]] || error 'URL must name a file or a directory below /slcs/.'
[[ $path =~ ^[A-Za-z0-9._/-]+$ ]] || error 'URL path contains unsupported characters (including queries or fragments).'
[[ $path != *//* && /$path/ != */../* && /$path/ != */./* ]] || error 'URL path must not contain empty, . or .. components.'

if [[ $years_set == 1 ]]; then
	[[ $url == */ ]] || error '--years requires a parent directory URL ending in /.'
	[[ ${path%/} != */[0-9][0-9][0-9][0-9] ]] || error '--years requires the parent URL, without a year component.'
	[[ $years =~ ^([0-9]{4})(-([0-9]{4}))?$ ]] || error 'YEARS must be YYYY or YYYY-YYYY.'
	first=$((10#${BASH_REMATCH[1]}))
	last=$((10#${BASH_REMATCH[3]:-${BASH_REMATCH[1]}}))
	[[ $first -ge 1 && $last -ge $first ]] || error 'YEARS must be a nonzero, ascending range.'
elif [[ $url != */ ]]; then
	[[ $list_mode == 0 ]] || error '--list requires a directory URL ending in /.'
	[[ $pattern_set == 0 ]] || error '--pattern applies only to directory URLs.'
fi

command -v wget >/dev/null 2>&1 || error 'GNU Wget is required.'
[[ $(wget --no-config --version 2>/dev/null) == GNU\ Wget* ]] || error 'GNU Wget with --no-config support is required.'

collect_files() {
	local request=$1 request_path html line name entry matched status
	local -a filters=()
	request_path=${request#"$root"}
	if html=$(wget --no-config --no-hsts --quiet --output-document=- \
		--tries=3 --timeout=60 --waitretry=10 --max-redirect=0 "$request"); then
		:
	else
		status=$?
		printf 'Could not list %s (Wget exit status %s).\n' "$request" "$status" >&2
		return "$status"
	fi
	if [[ $html != *"<title>Index of /${request_path%/}</title>"* ]]; then
		printf 'No Apache directory listing found at %s.\n' "$request" >&2
		return 1
	fi
	[[ $pattern_set == 0 ]] || IFS=, read -r -a filters <<< "$pattern"
	while IFS= read -r line; do
		[[ $line == *'<tr><td '*'<td><a href="'* ]] || continue
		name=${line#*'<td><a href="'}
		name=${name%%'"'*}
		[[ $name =~ ^[A-Za-z0-9._-]+$ && $name != . && $name != .. ]] || continue
		[[ $name != index.html* && $name != robots.txt ]] || continue
		matched=$((1 - pattern_set))
		for entry in "${filters[@]}"; do
			[[ -n $entry ]] || continue
			case $entry in
				*'*'*|*'?'*|*'['*|*']'*) [[ $name == $entry ]] && matched=1 ;;
				*) [[ $name == *"$entry" ]] && matched=1 ;;
			esac
			[[ $matched == 0 ]] || break
		done
		[[ $matched == 1 ]] && printf '%s\n' "$name"
	done <<< "$html"
}

fetch() {
	local request=$1 request_path basepath slashes cut dest name status rc=0
	local -a files=()
	request_path=${request#"$root"}
	if [[ $request == */ ]]; then
		basepath=${request_path%/}
	else
		basepath=${request_path%/*}
	fi
	slashes=${basepath//[^\/]/}
	cut=${#slashes}
	# Preserve the same output layout as --force-directories + --cut-dirs.
	dest=$outdir
	if [[ $cut -eq 0 ]]; then
		dest="$outdir/$basepath"
	else
		local trimmed=$basepath i
		for ((i=0; i<cut; i++)); do
			trimmed=${trimmed#*/}
		done
		[[ -z $trimmed || $trimmed == "$basepath" ]] || dest="$outdir/$trimmed"
	fi

	if [[ $request == */ ]]; then
		mapfile -t files < <(collect_files "$request") || return $?
		if [[ ${#files[@]} -eq 0 ]]; then
			printf 'No matching files found in %s.\n' "$request" >&2
			return 1
		fi
		mkdir -p "$dest"
		for name in "${files[@]}"; do
			wget --no-config --no-hsts --continue --tries=3 --timeout=60 \
				--waitretry=10 --max-redirect=0 --directory-prefix="$dest" \
				"${request}${name}" || status=$?
			if [[ ${status:-0} -ne 0 ]]; then
				rc=$status
				status=0
			fi
		done
		return "$rc"
	fi

	wget --no-config --continue --tries=3 --timeout=60 --waitretry=10 \
		--max-redirect=0 --force-directories --no-host-directories --cut-dirs="$cut" \
		--directory-prefix="$outdir" "$request"
}

# Parse file rows from DataPub's Apache autoindex; never follow their links.
list_directory() {
	local request=$1 request_path html line name entry matched status prefix
	local -a filters=()
	request_path=${request#"$root"}
	if html=$(wget --no-config --no-hsts --quiet --output-document=- \
		--tries=3 --timeout=60 --waitretry=10 --max-redirect=0 "$request"); then
		:
	else
		status=$?
		printf 'Could not list %s (Wget exit status %s).\n' "$request" "$status" >&2
		return "$status"
	fi
	if [[ $html != *"<title>Index of /${request_path%/}</title>"* ]]; then
		printf 'No Apache directory listing found at %s.\n' "$request" >&2
		return 1
	fi
	prefix=${request_path%/}
	prefix=${prefix##*/}
	[[ $pattern_set == 0 ]] || IFS=, read -r -a filters <<< "$pattern"
	while IFS= read -r line; do
		[[ $line == *'<tr><td '*'<td><a href="'* ]] || continue
		name=${line#*'<td><a href="'}
		name=${name%%'"'*}
		[[ $name =~ ^[A-Za-z0-9._-]+$ && $name != . && $name != .. ]] || continue
		[[ $name != index.html* && $name != robots.txt ]] || continue
		matched=$((1 - pattern_set))
		for entry in "${filters[@]}"; do
			[[ -n $entry ]] || continue
			case $entry in
				*'*'*|*'?'*|*'['*|*']'*) [[ $name == $entry ]] && matched=1 ;;
				*) [[ $name == *"$entry" ]] && matched=1 ;;
			esac
			[[ $matched == 0 ]] || break
		done
		[[ $matched == 1 ]] && printf '%s/%s\n' "$prefix" "$name"
	done <<< "$html"
}

if [[ $years_set == 0 ]]; then
	if [[ $list_mode == 1 ]]; then list_directory "$url"; else fetch "$url"; fi
else
	result=0
	for ((year=first; year<=last; year++)); do
		printf -v year_dir '%04d' "$year"
		if [[ $list_mode == 1 ]]; then
			list_directory "$url$year_dir/"
			status=$?
		else
			fetch "$url$year_dir/"
			status=$?
		fi
		if [[ $status != 0 ]]; then
			printf 'Year %s failed (exit status %s).\n' "$year_dir" "$status" >&2
			[[ $result != 0 ]] || result=$status
		fi
	done
	exit "$result"
fi
