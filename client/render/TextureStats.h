/*
 * TextureStats.h, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */
#pragma once

/// TEMPORARY memory check: image textures alive and object animations kept by the map renderer
struct TextureStats
{
	static inline std::atomic<int64_t> textures{0};
	static inline std::atomic<int64_t> textureBytes{0};
	static inline std::atomic<int64_t> mapAnimations{0};

	static void created(int w, int h)
	{
		++textures;
		textureBytes += static_cast<int64_t>(w) * h * 4;
	}

	static void destroyed(int w, int h)
	{
		--textures;
		textureBytes -= static_cast<int64_t>(w) * h * 4;
	}
};
