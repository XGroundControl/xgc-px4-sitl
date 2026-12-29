# PX4 SITL 1.12.3

ROS Noetic runtime and Gazebo Classic models for Ubuntu 20.04 on amd64 and arm64.

Install the matching runtime and Gazebo packages with apt, then check the launch file.

~~~sh
sudo apt install ros-noetic-xgc-gazebo-sim-px4-1-12
roslaunch --files gazebo_sim_px4_1_12 iris.launch
~~~

To build both packages, run `.xgc2/scripts/build_runtime_deb_in_docker.sh`.
The build uses the upstream versions in `manifest/px4_runtime.yaml`.
It requires Docker and network access for dependencies. Output goes to `debs/`.

The packaged set omits R1 Rover, Matrice 100 and Matrice 100 Optical Flow.
See [NOTICE](NOTICE) for component licenses and credits.
