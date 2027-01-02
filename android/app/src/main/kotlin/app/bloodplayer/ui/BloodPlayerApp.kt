package app.bloodplayer.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavDestination.Companion.hierarchy
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.designsystem.BloodTheme
import app.bloodplayer.model.AppTheme
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.album.AlbumDetailScreen
import app.bloodplayer.ui.artist.ArtistDetailScreen
import app.bloodplayer.ui.eq.EqualizerScreen
import app.bloodplayer.ui.home.HomeScreen
import app.bloodplayer.ui.library.LibraryScreen
import app.bloodplayer.ui.navigation.Destination
import app.bloodplayer.ui.navigation.Routes
import app.bloodplayer.ui.player.MiniPlayer
import app.bloodplayer.ui.player.PlayerScreen
import app.bloodplayer.ui.playlist.PlaylistDetailScreen
import app.bloodplayer.ui.settings.SettingsScreen

@Composable
fun BloodPlayerApp() {
    val app = LocalContext.current.applicationContext as BloodPlayerApplication
    val theme by app.container.settingsRepository.theme.collectAsState(initial = AppTheme.SYSTEM)
    val darkTheme = when (theme) {
        AppTheme.SYSTEM -> isSystemInDarkTheme()
        AppTheme.DARK -> true
        AppTheme.LIGHT -> false
    }

    BloodTheme(darkTheme = darkTheme) {
        val playerViewModel: PlayerViewModel = viewModel()
        val playerState by playerViewModel.state.collectAsState()
        val snackbarHostState = remember { SnackbarHostState() }
        val navController = rememberNavController()
        val backStackEntry by navController.currentBackStackEntryAsState()
        val currentDestination = backStackEntry?.destination
        val currentRoute = currentDestination?.route
        val isTab = Destination.entries.any { it.route == currentRoute }

        LaunchedEffect(playerState.errorMessage) {
            val msg = playerState.errorMessage ?: return@LaunchedEffect
            snackbarHostState.showSnackbar(msg)
            playerViewModel.clearError()
        }

        Scaffold(
            containerColor = MaterialTheme.colorScheme.background,
            snackbarHost = { SnackbarHost(snackbarHostState) },
            bottomBar = {
                if (isTab) {
                    Column {
                        AnimatedVisibility(
                            visible = playerState.queueSize > 0,
                            enter = slideInVertically(tween(240)) { it } + fadeIn(tween(200)),
                            exit = slideOutVertically(tween(200)) { it } + fadeOut(tween(160)),
                        ) {
                            MiniPlayer(
                                viewModel = playerViewModel,
                                onClick = { navController.navigate(Routes.Player) },
                            )
                        }
                        NavigationBar {
                            Destination.entries.forEach { destination ->
                                val selected = currentDestination?.hierarchy
                                    ?.any { it.route == destination.route } == true
                                NavigationBarItem(
                                    selected = selected,
                                    onClick = {
                                        navController.navigate(destination.route) {
                                            popUpTo(navController.graph.startDestinationId) {
                                                saveState = true
                                            }
                                            launchSingleTop = true
                                            restoreState = true
                                        }
                                    },
                                    icon = {
                                        Icon(
                                            imageVector = destination.icon,
                                            contentDescription = destination.label,
                                        )
                                    },
                                    label = { Text(destination.label) },
                                )
                            }
                        }
                    }
                }
            },
        ) { innerPadding ->
            NavHost(
                navController = navController,
                startDestination = Destination.Home.route,
                modifier = Modifier.padding(innerPadding),
                enterTransition = { fadeIn(tween(220)) + slideInHorizontally(tween(240)) { it / 16 } },
                exitTransition = { fadeOut(tween(160)) },
                popEnterTransition = { fadeIn(tween(220)) + slideInHorizontally(tween(240)) { -it / 16 } },
                popExitTransition = { fadeOut(tween(180)) + slideOutHorizontally(tween(220)) { it / 12 } },
            ) {
                composable(Destination.Home.route) {
                    HomeScreen(
                        playerViewModel = playerViewModel,
                        onOpenPlaylist = { id -> navController.navigate(Routes.playlist(id)) },
                        onOpenAlbum = { title, artist -> navController.navigate(Routes.album(title, artist)) },
                        onOpenArtist = { name, artistId -> navController.navigate(Routes.artist(name, artistId)) },
                    )
                }
                composable(Destination.Library.route) {
                    LibraryScreen(
                        playerViewModel = playerViewModel,
                        onOpenPlaylist = { id -> navController.navigate(Routes.playlist(id)) },
                        onOpenAlbum = { title, artist -> navController.navigate(Routes.album(title, artist)) },
                        onOpenArtist = { name, artistId -> navController.navigate(Routes.artist(name, artistId)) },
                    )
                }
                composable(Destination.Settings.route) {
                    SettingsScreen(
                        onOpenEqualizer = { navController.navigate(Routes.Equalizer) },
                    )
                }

                composable(
                    route = Routes.Player,
                    enterTransition = { slideInVertically(tween(300)) { it } + fadeIn(tween(220)) },
                    exitTransition = { slideOutVertically(tween(240)) { it } + fadeOut(tween(180)) },
                    popEnterTransition = { fadeIn(tween(200)) },
                    popExitTransition = { slideOutVertically(tween(260)) { it } + fadeOut(tween(180)) },
                ) {
                    PlayerScreen(
                        viewModel = playerViewModel,
                        onBack = { navController.popBackStack() },
                        onOpenEqualizer = { navController.navigate(Routes.Equalizer) },
                    )
                }
                composable(Routes.Equalizer) {
                    EqualizerScreen(
                        onBack = { navController.popBackStack() },
                    )
                }
                composable(
                    route = Routes.Playlist,
                    arguments = listOf(navArgument("playlistId") { type = NavType.StringType }),
                ) {
                    PlaylistDetailScreen(
                        playerViewModel = playerViewModel,
                        onBack = { navController.popBackStack() },
                    )
                }
                composable(
                    route = Routes.Artist,
                    arguments = listOf(
                        navArgument("name") { type = NavType.StringType; defaultValue = "" },
                        navArgument("artistId") { type = NavType.StringType; defaultValue = "" },
                    ),
                ) {
                    ArtistDetailScreen(
                        playerViewModel = playerViewModel,
                        onBack = { navController.popBackStack() },
                        onOpenAlbum = { title, artist, albumId ->
                            navController.navigate(Routes.album(title, artist, albumId))
                        },
                        onOpenArtist = { name, artistId ->
                            navController.navigate(Routes.artist(name, artistId))
                        },
                    )
                }
                composable(
                    route = Routes.Album,
                    arguments = listOf(
                        navArgument("title") { type = NavType.StringType; defaultValue = "" },
                        navArgument("artist") { type = NavType.StringType; defaultValue = "" },
                        navArgument("albumId") { type = NavType.StringType; defaultValue = "" },
                    ),
                ) {
                    AlbumDetailScreen(
                        playerViewModel = playerViewModel,
                        onBack = { navController.popBackStack() },
                        onOpenArtist = { name, artistId ->
                            navController.navigate(Routes.artist(name, artistId))
                        },
                    )
                }
            }
        }
    }
}
