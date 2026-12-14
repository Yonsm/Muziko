package source

// Apply 将解析后的 Config 原子应用到在线音源、电台与播客服务（支持启动初始化与运行期热重载）。
func Apply(cfg *Config, reg *OnlineRegistry, radios *RadioService, podcasts *PodcastService, cookies map[string]string) {
	cfg = ApplyDisabled(cfg)
	if cfg == nil {
		cfg = &Config{}
	}

	// 1. 在线音乐源与顶层页签顺序
	if reg != nil {
		providers := make([]*OnlineProvider, 0, len(cfg.Online))
		for _, src := range cfg.Online {
			providers = append(providers, NewOnlineProvider(src, cfg.Headers, cookies[src.ID()]))
		}
		reg.SetTabOrder(cfg.TabOrder(), cfg.LibraryDisabled())
		reg.ReplaceAll(providers)
	}

	// 2. 电台子源与精选电台
	if radios != nil {
		radioSpecs := make([]RadioSpec, 0, len(cfg.Radio))
		var stations []Station
		for i, src := range cfg.Radio {
			radioSpecs = append(radioSpecs, newRadioSpec(src, cfg.Headers, (i+1)*10))
			if len(src.Groups) > 0 {
				stations = append(stations, buildFeaturedStations(src)...)
			}
		}
		radios.SetSources(radioSpecs)
		radios.SetStations(stations)
	}

	// 3. 播客子源与精选播客
	if podcasts != nil {
		podcastSpecs := make([]PodcastSpec, 0, len(cfg.Podcast))
		var feeds []Feed
		for i, src := range cfg.Podcast {
			podcastSpecs = append(podcastSpecs, newPodcastSpec(src, cfg.Headers, (i+1)*10))
			if len(src.Groups) > 0 {
				feeds = append(feeds, buildFeaturedFeeds(src)...)
			}
		}
		podcasts.SetSources(podcastSpecs)
		podcasts.SetFeeds(feeds)
	}
}
