//go:build !no_sources

package source

import _ "embed"

//go:embed sources.json
var BuiltinSourcesJSON []byte
