package engine

import "errors"

// Injected once by the Android host before loading the configuration.
var SettingsCrypt func([]byte, bool) ([]byte, error)

func localCrypt(data []byte, seal bool) ([]byte, error) {
	if SettingsCrypt == nil {
		return nil, errors.New("Android Keystore 未就绪")
	}
	return SettingsCrypt(data, seal)
}
